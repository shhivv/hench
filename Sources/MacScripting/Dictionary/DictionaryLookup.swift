import Foundation

/// Name and code indexes over a dictionary's suites, built once. Classes are merged across suites:
/// the Standard Suite's `application` plus every suite's extensions of it make one class.
final class DictionaryLookup: Sendable {
    typealias Dictionary = ScriptingDictionary

    let commands: [Dictionary.Command]
    let commandsByName: [String: Dictionary.Command]
    let classes: [Dictionary.ClassDefinition]
    let classesByName: [String: Int]
    let classesByCode: [FourCC: Int]
    let propertyNames: [FourCC: String]
    let propertyCodes: [String: FourCC]
    let enumerations: [String: Dictionary.Enumeration]
    let enumeratorNames: [FourCC: String]
    let enumeratorCodes: [String: FourCC]
    let recordTypes: [String: Dictionary.RecordType]
    let valueTypes: [String: Dictionary.ValueType]

    init(_ suites: [Dictionary.Suite]) {
        // Visible definitions win over hidden ones that reuse a name, as Script Editor shows them.
        let ordered = suites.filter { !$0.hidden } + suites.filter(\.hidden)

        var commands: [Dictionary.Command] = []
        var commandsByName: [String: Dictionary.Command] = [:]
        for command in ordered.flatMap(\.commands).sorted(by: { !$0.hidden && $1.hidden }) where commandsByName[command.name.lowercased()] == nil {
            commandsByName[command.name.lowercased()] = command
            commands.append(command)
        }

        // AppleScript sends get and set to every app whether or not its sdef lists them (Finder's does not),
        // so an object model always has them.
        if ordered.contains(where: { $0.classes.contains { $0.name.lowercased() == "application" } }) {
            for command in DictionaryLookup.implicitCommands where commandsByName[command.name] == nil {
                commandsByName[command.name] = command
                commands.append(command)
            }
        }

        var classes: [Dictionary.ClassDefinition] = []
        var byName: [String: Int] = [:]
        for definition in ordered.flatMap(\.classes) {
            if let index = byName[definition.name.lowercased()] {
                classes[index] = DictionaryLookup.merge(classes[index], definition)
            } else {
                byName[definition.name.lowercased()] = classes.count
                classes.append(definition)
            }
        }
        for extensionDefinition in ordered.flatMap(\.classExtensions) {
            guard let target = extensionDefinition.extends, let index = byName[target.lowercased()] else { continue }
            classes[index] = DictionaryLookup.merge(classes[index], extensionDefinition)
        }
        var byCode: [FourCC: Int] = [:]
        for (index, definition) in classes.enumerated() {
            if let plural = definition.plural, byName[plural.lowercased()] == nil { byName[plural.lowercased()] = index }
            if let id = definition.id, byName[id.lowercased()] == nil { byName[id.lowercased()] = index }
            if let code = definition.code, byCode[code] == nil { byCode[code] = index }
        }
        // Plurals the sdef leaves to the default "name + s".
        for (index, definition) in classes.enumerated() where definition.plural == nil && byName[definition.pluralName.lowercased()] == nil {
            byName[definition.pluralName.lowercased()] = index
        }

        var propertyNames: [FourCC: String] = [:]
        var propertyCodes: [String: FourCC] = [:]
        let allProperties = classes.flatMap(\.properties) + ordered.flatMap(\.recordTypes).flatMap(\.properties)
        for property in allProperties.sorted(by: { !$0.hidden && $1.hidden }) {
            guard let code = property.code else { continue }
            if propertyNames[code] == nil { propertyNames[code] = property.name }
            if propertyCodes[property.name.lowercased()] == nil { propertyCodes[property.name.lowercased()] = code }
        }

        var enumerations: [String: Dictionary.Enumeration] = [:]
        var enumeratorNames: [FourCC: String] = [:]
        var enumeratorCodes: [String: FourCC] = [:]
        for enumeration in ordered.flatMap(\.enumerations) {
            if enumerations[enumeration.name.lowercased()] == nil { enumerations[enumeration.name.lowercased()] = enumeration }
            for enumerator in enumeration.enumerators {
                guard let code = enumerator.code else { continue }
                if enumeratorNames[code] == nil { enumeratorNames[code] = enumerator.name }
                if enumeratorCodes[enumerator.name.lowercased()] == nil { enumeratorCodes[enumerator.name.lowercased()] = code }
            }
        }

        self.commands = commands
        self.commandsByName = commandsByName
        self.classes = classes
        self.classesByName = byName
        self.classesByCode = byCode
        self.propertyNames = propertyNames
        self.propertyCodes = propertyCodes
        self.enumerations = enumerations
        self.enumeratorNames = enumeratorNames
        self.enumeratorCodes = enumeratorCodes
        self.recordTypes = Swift.Dictionary(ordered.flatMap(\.recordTypes).map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        self.valueTypes = Swift.Dictionary(ordered.flatMap(\.valueTypes).map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
    }

    static let implicitCommands: [Dictionary.Command] = {
        typealias D = Dictionary
        let object = D.Parameter(name: nil, code: .directObject, types: [D.TypeReference("specifier")], description: "the object for the command")
        return [
            D.Command(name: "get", code: "coregetd", description: "Get the data for an object.", directParameter: object,
                      result: D.TypeReferences(types: [D.TypeReference("any")])),
            D.Command(name: "set", code: "coresetd", description: "Set an object's data.", directParameter: object,
                      parameters: [D.Parameter(name: "to", code: "data", types: [D.TypeReference("any")], description: "The new value.")]),
        ]
    }()

    static func merge(_ base: Dictionary.ClassDefinition, _ addition: Dictionary.ClassDefinition) -> Dictionary.ClassDefinition {
        var merged = base
        let knownProperties = Set(base.properties.map { $0.name.lowercased() })
        merged.properties += addition.properties.filter { !knownProperties.contains($0.name.lowercased()) }
        let knownElements = Set(base.elements.map { $0.type.lowercased() })
        merged.elements += addition.elements.filter { !knownElements.contains($0.type.lowercased()) }
        merged.respondsTo += addition.respondsTo.filter { !base.respondsTo.contains($0) }
        if merged.code == nil { merged.code = addition.code }
        if merged.inherits == nil { merged.inherits = addition.inherits }
        if merged.plural == nil { merged.plural = addition.plural }
        if merged.description == nil { merged.description = addition.description }
        return merged
    }

    func classDefinition(named name: String) -> Dictionary.ClassDefinition? {
        classesByName[name.lowercased()].map { classes[$0] }
    }

    func classDefinition(code: FourCC) -> Dictionary.ClassDefinition? {
        classesByCode[code].map { classes[$0] }
    }

    /// The class and its ancestors, nearest first, stopping at cycles.
    func lineage(_ definition: Dictionary.ClassDefinition) -> [Dictionary.ClassDefinition] {
        var chain = [definition]
        var seen: Set<String> = [definition.name.lowercased()]
        var current = definition
        while let parent = current.inherits.flatMap(classDefinition(named:)), seen.insert(parent.name.lowercased()).inserted {
            chain.append(parent)
            current = parent
        }
        return chain
    }

    /// Every property of a class, its own first, then inherited ones it does not redefine.
    func allProperties(_ definition: Dictionary.ClassDefinition) -> [Dictionary.Property] {
        var seen = Set<String>()
        return lineage(definition).flatMap(\.properties).filter { seen.insert($0.name.lowercased()).inserted }
    }

    func allElements(_ definition: Dictionary.ClassDefinition) -> [Dictionary.Element] {
        var seen = Set<String>()
        return lineage(definition).flatMap(\.elements).filter { seen.insert($0.type.lowercased()).inserted }
    }
}

extension ScriptingDictionary: TermNaming {
    /// Commands by name, visible definitions first and each name once.
    public var commands: [Command] { lookup.commands }

    /// Classes merged across suites and extensions, each once.
    public var classes: [ClassDefinition] { lookup.classes }

    /// A command by name, case-insensitively.
    public func command(named name: String) -> Command? { lookup.commandsByName[name.lowercased()] }

    /// A class by singular name, plural or sdef id, with every suite's extensions merged in.
    public func classDefinition(named name: String) -> ClassDefinition? { lookup.classDefinition(named: name) }

    /// A class by its four-char code.
    public func classDefinition(code: FourCC) -> ClassDefinition? { lookup.classDefinition(code: code) }

    /// A class's properties including inherited ones.
    public func properties(of definition: ClassDefinition) -> [Property] { lookup.allProperties(definition) }

    /// A class's element types including inherited ones.
    public func elements(of definition: ClassDefinition) -> [Element] { lookup.allElements(definition) }

    /// An enumeration by name.
    public func enumeration(named name: String) -> Enumeration? { lookup.enumerations[name.lowercased()] }

    /// A record type by name.
    public func recordType(named name: String) -> RecordType? { lookup.recordTypes[name.lowercased()] }

    /// A value type by name.
    public func valueType(named name: String) -> ValueType? { lookup.valueTypes[name.lowercased()] }

    /// The classes an app holds at its top level (its documents, windows, accounts…): the most useful entry points.
    public var topLevelClasses: [String] {
        guard let application = classDefinition(named: "application") else { return [] }
        return elements(of: application).filter { !$0.hidden }.map(\.type)
    }

    // MARK: TermNaming

    public func className(for code: FourCC) -> String? {
        lookup.classDefinition(code: code)?.name ?? StandardTerms.shared.className(for: code)
    }

    public func pluralClassName(for code: FourCC) -> String? {
        lookup.classDefinition(code: code)?.pluralName ?? StandardTerms.shared.pluralClassName(for: code)
    }

    public func propertyName(for code: FourCC) -> String? {
        lookup.propertyNames[code] ?? StandardTerms.shared.propertyName(for: code)
    }

    public func enumeratorName(for code: FourCC) -> String? {
        lookup.enumeratorNames[code] ?? StandardTerms.shared.enumeratorName(for: code)
    }

    public func classCode(named name: String) -> FourCC? {
        lookup.classDefinition(named: name)?.code ?? StandardTerms.shared.classCode(named: name)
    }

    public func propertyCode(named name: String, inClass: FourCC?) -> FourCC? {
        if let inClass, let definition = lookup.classDefinition(code: inClass),
           let property = lookup.allProperties(definition).first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return property.code
        }
        return lookup.propertyCodes[name.lowercased()] ?? StandardTerms.shared.propertyCode(named: name, inClass: inClass)
    }

    public func enumeratorCode(named name: String, inEnumeration: String?) -> FourCC? {
        if let inEnumeration, let enumeration = enumeration(named: inEnumeration) {
            return enumeration.enumerators.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.code
        }
        return lookup.enumeratorCodes[name.lowercased()] ?? StandardTerms.shared.enumeratorCode(named: name, inEnumeration: nil)
    }

    public func propertyClass(_ code: FourCC, inClass: FourCC?) -> FourCC? {
        let candidates = inClass.flatMap(lookup.classDefinition(code:)).map(lookup.allProperties) ?? lookup.classes.flatMap(\.properties)
        guard let property = candidates.first(where: { $0.code == code }) ?? lookup.classes.flatMap(\.properties).first(where: { $0.code == code }) else {
            return StandardTerms.shared.propertyClass(code, inClass: inClass)
        }
        return property.types.lazy.compactMap { self.lookup.classDefinition(named: $0.name)?.code }.first
    }
}
