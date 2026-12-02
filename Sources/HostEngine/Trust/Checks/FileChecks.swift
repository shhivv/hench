import Foundation
import HostKit

/// file_exists, file_contains and file_matches_json.
enum FileChecks {
    /// Files larger than this are not read whole for a check.
    static let maxBytes = 10 * 1024 * 1024
    /// How much of what was read goes back as `observed`.
    static let excerptLength = 200

    static func register(in registry: CheckRegistry) {
        registry.register("file_exists", CheckClosure(exists))
        registry.register("file_contains", CheckClosure { _, args, context in
            try contains(args, guard: context.registry.readGuard)
        })
        registry.register("file_matches_json", CheckClosure { _, args, context in
            try matchesJSON(args, guard: context.registry.readGuard)
        })
    }

    /// `{"path": "~/x.txt", "exists": true, "type": "file" | "directory"}`.
    private static func exists(_ check: CheckSpec, _ args: Arguments, _ context: CheckContext) async throws -> CheckOutcome {
        let path = HostPaths.expand(try args.string("path"))
        let wanted = try args.bool("exists", default: true)
        let type = try args.optionalString("type")
        guard type == nil || type == "file" || type == "directory" else { throw HostError.invalidArguments("type must be file or directory") }
        var isDirectory: ObjCBool = false
        let present = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        let actualType = present ? (isDirectory.boolValue ? "directory" : "file") : nil
        var observed: [String: JSONValue] = ["exists": .bool(present)]
        if let actualType { observed["type"] = .string(actualType) }
        if present, !isDirectory.boolValue, let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber {
            observed["size"] = .number(size.doubleValue)
        }
        let passed = wanted ? present && (type == nil || type == actualType) : !present
        return CheckOutcome(passed: passed, observed: .object(observed), channel: ChannelUse(.data, "file"))
    }

    /// `{"path": …, "text": "…"}` or `{"path": …, "regex": "…"}`, with optional `case_insensitive`.
    private static func contains(_ args: Arguments, guard readGuard: FileReadGuard) throws -> CheckOutcome {
        let text = try args.optionalString("text"), pattern = try args.optionalString("regex")
        guard (text == nil) != (pattern == nil) else { throw HostError.invalidArguments("file_contains needs exactly one of text and regex") }
        let caseInsensitive = try args.bool("case_insensitive")
        let content = String(decoding: try read(try args.string("path"), readGuard), as: UTF8.self)
        let range: Range<String.Index>?
        if let text {
            range = content.range(of: text, options: caseInsensitive ? [.caseInsensitive] : [])
        } else {
            let expression: NSRegularExpression
            do { expression = try NSRegularExpression(pattern: pattern!, options: caseInsensitive ? [.caseInsensitive] : []) } catch {
                throw HostError.invalidArguments("regex is not a valid regular expression")
            }
            range = expression.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)).flatMap { Range($0.range, in: content) }
        }
        let observed: JSONValue = range.map { ["match": .string(String(content[$0].prefix(excerptLength)))] }
            ?? ["excerpt": .string(String(content.prefix(excerptLength))), "length": .number(Double(content.count))]
        return CheckOutcome(passed: range != nil, observed: observed, channel: ChannelUse(.data, "file"))
    }

    /// `{"path": …, "expected": {…}, "json_path": "a.b.0", "mode": "subset" | "exact"}`. In subset mode every key
    /// of an expected object must match; arrays match element by element.
    private static func matchesJSON(_ args: Arguments, guard readGuard: FileReadGuard) throws -> CheckOutcome {
        guard let expected = args.values["expected"] else { throw HostError.invalidArguments("file_matches_json needs expected") }
        let mode = try args.optionalString("mode") ?? "subset"
        guard mode == "subset" || mode == "exact" else { throw HostError.invalidArguments("mode must be subset or exact") }
        let data = try read(try args.string("path"), readGuard)
        let document: JSONValue
        do { document = try JSONDecoder().decode(JSONValue.self, from: data) } catch {
            return CheckOutcome(passed: false, observed: ["excerpt": .string(String(decoding: data.prefix(excerptLength), as: UTF8.self))],
                                message: "The file is not JSON", channel: ChannelUse(.data, "file"))
        }
        let jsonPath = try args.optionalString("json_path") ?? ""
        guard let actual = StepResolver.value(at: jsonPath, in: document) else {
            return CheckOutcome(passed: false, observed: .null, message: "No value at \(jsonPath)", channel: ChannelUse(.data, "file"))
        }
        let passed = mode == "exact" ? actual == expected : subset(expected, of: actual)
        let text = actual.jsonString()
        let observed: JSONValue = text.count <= 1000 ? actual : ["truncated": .string(String(text.prefix(1000)))]
        return CheckOutcome(passed: passed, observed: observed, channel: ChannelUse(.data, "file"))
    }

    static func subset(_ expected: JSONValue, of actual: JSONValue) -> Bool {
        switch (expected, actual) {
        case (.object(let want), .object(let have)):
            return want.allSatisfy { key, value in have[key].map { subset(value, of: $0) } ?? false }
        case (.array(let want), .array(let have)):
            return want.count == have.count && zip(want, have).allSatisfy { subset($0, of: $1) }
        default:
            return expected == actual
        }
    }

    private static func read(_ rawPath: String, _ readGuard: FileReadGuard) throws -> Data {
        let path = HostPaths.expand(rawPath)
        if let refusal = readGuard(path) { throw refusal }
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: path) } catch {
            throw HostError.notFound("No file at \(path)")
        }
        if let size = attributes[.size] as? NSNumber, size.intValue > maxBytes {
            throw HostError.invalidArguments("\(path) is larger than \(maxBytes / 1024 / 1024) MB")
        }
        do { return try Data(contentsOf: URL(fileURLWithPath: path)) } catch {
            throw HostError.permission("Cannot read \(path)")
        }
    }
}
