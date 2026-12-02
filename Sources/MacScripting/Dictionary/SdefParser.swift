import Foundation
import HostKit

/// Parses sdef XML into a `ScriptingDictionary`, following `xi:include` of shared suites
/// (most Cocoa apps include /System/Library/ScriptingDefinitions/CocoaStandard.sdef).
///
/// Includes are followed only for local `.sdef` files, never over the network, and external DTDs and
/// entities are never loaded. The XPointer forms apps use are supported: all suites
/// (`/dictionary/suite`), one suite by name, and a suite's contents minus some commands
/// (`/dictionary/suite/node()[not(self::command and @name = 'save')]`).
public struct SdefParser: Sendable {
    public typealias IncludeLoader = @Sendable (URL) throws -> Data

    public var includeLoader: IncludeLoader
    public var maxIncludeDepth: Int

    /// `includeLoader` reads xi:include targets; the default reads local .sdef files only.
    public init(includeLoader: @escaping IncludeLoader = { try SdefParser.loadLocalSdef($0) }, maxIncludeDepth: Int = 4) {
        self.includeLoader = includeLoader
        self.maxIncludeDepth = maxIncludeDepth
    }

    /// Reads an included file: local `.sdef` files only.
    public static func loadLocalSdef(_ url: URL) throws -> Data {
        guard url.isFileURL, url.pathExtension.lowercased() == "sdef" else {
            throw HostError.invalidArguments("Only local .sdef files are included, not \(url.absoluteString)")
        }
        return try Data(contentsOf: url)
    }

    /// Parses sdef XML, following includes; unreadable includes become warnings.
    public func parse(_ data: Data) throws -> ScriptingDictionary {
        var warnings: [String] = []
        let root = try SdefParser.rootElement(data)
        guard root.name == "dictionary" else { throw HostError(.scriptError, "Not a scripting dictionary: the root element is <\(root.name ?? "")>") }
        var suites: [ScriptingDictionary.Suite] = []
        for child in root.childElements {
            if child.name == "suite" {
                suites.append(suite(child, depth: 0, warnings: &warnings))
            } else if child.isInclude {
                for node in included(child, depth: 0, warnings: &warnings) where node.name == "suite" {
                    suites.append(suite(node, depth: 1, warnings: &warnings))
                }
            }
        }
        return ScriptingDictionary(title: root.attr("title"), suites: suites, warnings: warnings)
    }

    static func rootElement(_ data: Data) throws -> XMLElement {
        do {
            let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
            guard let root = document.rootElement() else { throw HostError(.scriptError, "The scripting dictionary is empty") }
            return root
        } catch let error as HostError {
            throw error
        } catch {
            throw HostError(.scriptError, "The scripting dictionary is not valid XML: \(error.localizedDescription)")
        }
    }

    // MARK: Includes

    /// The nodes an `xi:include` selects.
    func included(_ include: XMLElement, depth: Int, warnings: inout [String]) -> [XMLElement] {
        guard depth < maxIncludeDepth else {
            warnings.append("Includes nest deeper than \(maxIncludeDepth); stopped")
            return []
        }
        guard let href = include.attr("href"), let url = URL(string: href), url.isFileURL else {
            warnings.append("Skipped an include that is not a local file: \(include.attr("href") ?? "")")
            return []
        }
        let root: XMLElement
        do {
            root = try SdefParser.rootElement(try includeLoader(url))
        } catch {
            warnings.append("Could not include \(url.path): \(HostError.from(error).message)")
            return []
        }
        // Nested includes inside the included file are expanded in place first.
        var suites: [XMLElement] = []
        for child in root.childElements {
            if child.name == "suite" { suites.append(child) }
            else if child.isInclude { suites += included(child, depth: depth + 1, warnings: &warnings).filter { $0.name == "suite" } }
        }
        let pointer = SdefParser.xpointer(include.attr("xpointer"))
        switch pointer {
        case .suites(let name):
            return suites.filter { name == nil || $0.attr("name") == name }
        case .suiteContents(let excludedCommands):
            return suites.flatMap(\.childElements).filter { node in
                !(node.name == "command" && excludedCommands.contains(node.attr("name") ?? ""))
            }
        case .unsupported(let text):
            warnings.append("Skipped an include with an unsupported XPointer: \(text)")
            return []
        }
    }

    enum XPointer: Equatable {
        /// Whole suites, all or the one with this name.
        case suites(name: String?)
        /// The children of every suite, except commands with these names.
        case suiteContents(excludingCommands: Set<String>)
        case unsupported(String)
    }

    static func xpointer(_ text: String?) -> XPointer {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return .suites(name: nil) }
        guard text.hasPrefix("xpointer("), text.hasSuffix(")") else { return .unsupported(text) }
        let path = String(text.dropFirst("xpointer(".count).dropLast()).trimmingCharacters(in: .whitespaces)
        if path == "/dictionary/suite" { return .suites(name: nil) }
        if let name = firstMatch(#"^/dictionary/suite\[@name\s*=\s*'([^']*)'\]$"#, in: path) { return .suites(name: name) }
        if path == "/dictionary/suite/node()" || path == "/dictionary/suite/*" { return .suiteContents(excludingCommands: []) }
        if path.hasPrefix("/dictionary/suite/node()["), path.contains("not(self::command") {
            return .suiteContents(excludingCommands: Set(allMatches(#"@name\s*=\s*'([^']*)'"#, in: path)))
        }
        return .unsupported(text)
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? { allMatches(pattern, in: text).first }

    static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    // MARK: Elements

    func suite(_ element: XMLElement, depth: Int, warnings: inout [String]) -> ScriptingDictionary.Suite {
        var suite = ScriptingDictionary.Suite(
            name: element.attr("name") ?? "", code: element.attr("code"), description: element.attr("description"), hidden: element.flag("hidden"))
        var children = element.childElements
        var index = 0
        while index < children.count {
            let child = children[index]
            index += 1
            switch child.name {
            case "command": if let command = command(child, warnings: &warnings) { suite.commands.append(command) }
            case "event": if let event = command(child, warnings: &warnings) { suite.events.append(event) }
            case "class": suite.classes.append(classDefinition(child, warnings: &warnings))
            case "class-extension": suite.classExtensions.append(classDefinition(child, warnings: &warnings))
            case "enumeration": suite.enumerations.append(enumeration(child, warnings: &warnings))
            case "record-type":
                suite.recordTypes.append(ScriptingDictionary.RecordType(
                    name: child.attr("name") ?? "", code: code(child, warnings: &warnings), description: child.attr("description"),
                    properties: child.childElements(named: "property").map { property($0, warnings: &warnings) }))
            case "value-type":
                suite.valueTypes.append(ScriptingDictionary.ValueType(name: child.attr("name") ?? "", code: code(child, warnings: &warnings), description: child.attr("description")))
            default:
                // A suite-level include splices the included nodes in where it stands.
                if child.isInclude { children.insert(contentsOf: included(child, depth: depth, warnings: &warnings), at: index) }
            }
        }
        return suite
    }

    func command(_ element: XMLElement, warnings: inout [String]) -> ScriptingDictionary.Command? {
        let name = element.attr("name") ?? ""
        guard let code = element.attr("code"), FourCC.eventCode(code) != nil else {
            warnings.append("Skipped command \"\(name)\": its code is not eight characters")
            return nil
        }
        let direct = element.childElements(named: "direct-parameter").first.map { node in
            ScriptingDictionary.Parameter(name: nil, code: .directObject, types: types(node), optional: node.flag("optional"),
                                          description: node.attr("description"), hidden: node.flag("hidden"))
        }
        let parameters = element.childElements(named: "parameter").map { node in
            ScriptingDictionary.Parameter(name: node.attr("name") ?? "", code: self.code(node, warnings: &warnings), types: types(node),
                                          optional: node.flag("optional"), description: node.attr("description"), hidden: node.flag("hidden"),
                                          cocoaKey: node.cocoa("key"))
        }
        let result = element.childElements(named: "result").first.map { node in
            ScriptingDictionary.TypeReferences(types: types(node), description: node.attr("description"))
        }
        return ScriptingDictionary.Command(name: name, code: code, description: element.attr("description"), hidden: element.flag("hidden"),
                                           directParameter: direct, parameters: parameters, result: result, cocoaClass: element.cocoa("class"))
    }

    func classDefinition(_ element: XMLElement, warnings: inout [String]) -> ScriptingDictionary.ClassDefinition {
        var properties = element.childElements(named: "property").map { property($0, warnings: &warnings) }
        // <contents> is a property under another tag (the contents of a container).
        properties += element.childElements(named: "contents").map { property($0, warnings: &warnings, defaultName: "contents") }
        let elements = element.childElements(named: "element").map { node in
            ScriptingDictionary.Element(type: node.attr("type") ?? "", access: access(node.attr("access")), hidden: node.flag("hidden"), cocoaKey: node.cocoa("key"))
        }
        let respondsTo = element.childElements(named: "responds-to").compactMap { $0.attr("command") ?? $0.attr("name") }
        let extends = element.attr("extends")
        return ScriptingDictionary.ClassDefinition(
            name: element.attr("name") ?? extends ?? "", code: element.attr("code") == nil ? nil : code(element, warnings: &warnings),
            id: element.attr("id"), plural: element.attr("plural"), inherits: element.attr("inherits"), extends: extends,
            description: element.attr("description"), hidden: element.flag("hidden"), cocoaClass: element.cocoa("class"),
            properties: properties, elements: elements, respondsTo: respondsTo)
    }

    func property(_ element: XMLElement, warnings: inout [String], defaultName: String = "") -> ScriptingDictionary.Property {
        ScriptingDictionary.Property(name: element.attr("name") ?? defaultName, code: code(element, warnings: &warnings), types: types(element),
                                     access: access(element.attr("access")), description: element.attr("description"),
                                     hidden: element.flag("hidden"), cocoaKey: element.cocoa("key"))
    }

    func enumeration(_ element: XMLElement, warnings: inout [String]) -> ScriptingDictionary.Enumeration {
        let enumerators = element.childElements(named: "enumerator").map { node in
            ScriptingDictionary.Enumerator(name: node.attr("name") ?? "", code: code(node, warnings: &warnings), description: node.attr("description"), hidden: node.flag("hidden"))
        }
        return ScriptingDictionary.Enumeration(name: element.attr("name") ?? "", code: code(element, warnings: &warnings),
                                               description: element.attr("description"), hidden: element.flag("hidden"), enumerators: enumerators)
    }

    /// Types from the `type` attribute ("text", "list of file") and from <type> children.
    func types(_ element: XMLElement) -> [ScriptingDictionary.TypeReference] {
        var references: [ScriptingDictionary.TypeReference] = []
        if let type = element.attr("type") { references.append(SdefParser.typeReference(type, list: element.flag("list"))) }
        for child in element.childElements(named: "type") {
            if let type = child.attr("type") { references.append(SdefParser.typeReference(type, list: child.flag("list"))) }
        }
        return references
    }

    static func typeReference(_ text: String, list: Bool) -> ScriptingDictionary.TypeReference {
        if text.hasPrefix("list of ") { return ScriptingDictionary.TypeReference(String(text.dropFirst("list of ".count)), isList: true) }
        return ScriptingDictionary.TypeReference(text, isList: list)
    }

    func code(_ element: XMLElement, warnings: inout [String]) -> FourCC? {
        guard let text = element.attr("code") else { return nil }
        guard let code = FourCC(text) else {
            warnings.append("Ignored code \"\(text)\" of \(element.name ?? "") \"\(element.attr("name") ?? "")\": not four characters")
            return nil
        }
        return code
    }

    func access(_ text: String?) -> ScriptingDictionary.Access {
        text.flatMap(ScriptingDictionary.Access.init(rawValue:)) ?? .readWrite
    }
}

extension XMLElement {
    var childElements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }

    func childElements(named name: String) -> [XMLElement] { childElements.filter { $0.name == name } }

    func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue }

    func flag(_ name: String) -> Bool { attr(name)?.lowercased() == "yes" }

    /// An attribute of the element's <cocoa> child, such as its key or class.
    func cocoa(_ name: String) -> String? { childElements(named: "cocoa").first?.attr(name) }

    var isInclude: Bool { name == "xi:include" || (localName == "include" && uri == "http://www.w3.org/2003/XInclude") }
}
