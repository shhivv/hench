import Foundation
import HostKit

/// A tool generated from one command of an app's dictionary: a name, a description and a JSON input
/// schema a model can call, mapped back to the command's Apple Event by `AppleEventBuilder`.
public struct ScriptingTool: Codable, Hashable, Sendable {
    /// Such as `textedit_make`: lower case, `[a-z0-9_]`, at most 64 characters.
    public var name: String
    public var description: String
    /// A JSON Schema object. The direct parameter is `direct`; labelled parameters are snake_case names.
    public var inputSchema: JSONValue
    /// The command's name in the dictionary.
    public var command: String
    /// The eight-character Apple Event code ("corecrel").
    public var eventCode: String
    public var suite: String
    /// Only reads (get, count, exists).
    public var readOnly: Bool
    /// Consequential categories the command's name or description falls in; callers opt in through `allowed_risks`.
    public var risks: [RiskCategory]

    enum CodingKeys: String, CodingKey {
        case name, description, command, suite, risks
        case inputSchema = "input_schema", eventCode = "event_code", readOnly = "read_only"
    }

    /// The MCP tool definition: name, description, inputSchema and annotations.
    public var mcpDefinition: JSONValue {
        [
            "name": .string(name), "description": .string(description), "inputSchema": inputSchema,
            "annotations": ["readOnlyHint": .bool(readOnly), "destructiveHint": .bool(!readOnly && !risks.isEmpty)],
        ]
    }
}

/// Generates tools from a dictionary.
public enum ScriptingTools {
    /// Event codes of commands that only read.
    static let readOnlyCodes: Set<String> = ["coregetd", "corecnte", "coredoex"]

    /// One tool per visible command. `prefix` (such as the app's name) keeps tools of different apps apart.
    public static func tools(for dictionary: ScriptingDictionary, prefix: String?, includeHidden: Bool = false) -> [ScriptingTool] {
        let schemas = SchemaBuilder(dictionary: dictionary)
        let suites = Dictionary(dictionary.suites.flatMap { suite in suite.commands.map { ($0.name.lowercased(), suite.name) } },
                                uniquingKeysWith: { first, _ in first })
        var used = Set<String>()
        return dictionary.commands.filter { includeHidden || !$0.hidden }.map { command in
            var name = toolName(prefix: prefix, command: command.name)
            if !used.insert(name).inserted {
                name = String((name.prefix(55) + "_" + command.code.lowercased()).prefix(64))
                used.insert(name)
            }
            let readOnly = readOnlyCodes.contains(command.code)
            let label = command.name + " " + (command.description ?? "")
            return ScriptingTool(
                name: name, description: description(command, prefix: prefix), inputSchema: schemas.inputSchema(command),
                command: command.name, eventCode: command.code, suite: suites[command.name.lowercased()] ?? "",
                readOnly: readOnly, risks: readOnly ? [] : RiskCategory.allCases.filter { RiskCategory.of(label: label).contains($0) })
        }
    }

    static func description(_ command: ScriptingDictionary.Command, prefix: String?) -> String {
        var text = command.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? command.name
        if !text.hasSuffix(".") { text += "." }
        if let result = command.result?.types.map(\.name).joined(separator: " or "), !result.isEmpty { text += " Returns \(result)." }
        let app = prefix.map { " in \($0)" } ?? ""
        return "\(text) (AppleScript `\(command.name)`\(app); Apple Event \(command.code).)"
    }

    /// `textedit_make`, `safari_do_javascript`.
    public static func toolName(prefix: String?, command: String) -> String {
        let parts = [prefix, command].compactMap { $0 }.map(snakeCase).filter { !$0.isEmpty }
        return String(parts.joined(separator: "_").prefix(64))
    }

    /// Lower case words joined by underscores, only `[a-z0-9_]`.
    public static func snakeCase(_ text: String) -> String {
        var words: [String] = []
        var current = ""
        for character in text.folding(options: [.diacriticInsensitive], locale: nil) {
            if character.isASCII, character.isLetter || character.isNumber {
                current.append(Character(character.lowercased()))
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.joined(separator: "_")
    }

    /// Argument keys for a command's parameters: `direct`, then snake_case labels, made unique.
    static func parameterKeys(_ command: ScriptingDictionary.Command) -> [(key: String, parameter: ScriptingDictionary.Parameter)] {
        var keys: [(String, ScriptingDictionary.Parameter)] = []
        var used: Set<String> = []
        if let direct = command.directParameter {
            keys.append(("direct", direct))
            used.insert("direct")
        }
        for parameter in command.parameters {
            var key = snakeCase(parameter.name ?? "")
            if key.isEmpty || used.contains(key) { key = (key.isEmpty ? "param" : key) + "_" + snakeCase(parameter.code?.string ?? "\(keys.count)") }
            used.insert(key)
            keys.append((key, parameter))
        }
        return keys
    }
}
