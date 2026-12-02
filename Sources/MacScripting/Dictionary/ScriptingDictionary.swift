import Foundation

/// An app's scripting dictionary (sdef): its suites, commands, classes and enumerations, with the
/// four-character codes that Apple Events carry. Lookups merge class extensions and inheritance.
public struct ScriptingDictionary: Codable, Hashable, Sendable {
    public var title: String?
    public var suites: [Suite]
    /// Parts of the sdef the parser skipped (an include it could not follow, a malformed code).
    public var warnings: [String]

    let lookup: DictionaryLookup

    public init(title: String? = nil, suites: [Suite], warnings: [String] = []) {
        self.title = title
        self.suites = suites
        self.warnings = warnings
        self.lookup = DictionaryLookup(suites)
    }

    enum CodingKeys: String, CodingKey { case title, suites, warnings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(title: try c.decodeIfPresent(String.self, forKey: .title), suites: try c.decode([Suite].self, forKey: .suites),
                  warnings: try c.decodeIfPresent([String].self, forKey: .warnings) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encode(suites, forKey: .suites)
        try c.encode(warnings, forKey: .warnings)
    }

    public static func == (lhs: ScriptingDictionary, rhs: ScriptingDictionary) -> Bool {
        lhs.title == rhs.title && lhs.suites == rhs.suites && lhs.warnings == rhs.warnings
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(title)
        hasher.combine(suites)
    }

    /// A suite: a named group of commands and classes.
    public struct Suite: Codable, Hashable, Sendable {
        public var name: String
        public var code: String?
        public var description: String?
        public var hidden: Bool
        public var commands: [Command]
        /// Events the app sends to scripts (handlers such as Mail's rule actions), not commands to call.
        public var events: [Command]
        public var classes: [ClassDefinition]
        /// Classes from other suites that this suite adds properties and elements to.
        public var classExtensions: [ClassDefinition]
        public var enumerations: [Enumeration]
        public var recordTypes: [RecordType]
        public var valueTypes: [ValueType]

        public init(name: String, code: String? = nil, description: String? = nil, hidden: Bool = false, commands: [Command] = [],
                    events: [Command] = [], classes: [ClassDefinition] = [], classExtensions: [ClassDefinition] = [],
                    enumerations: [Enumeration] = [], recordTypes: [RecordType] = [], valueTypes: [ValueType] = []) {
            self.name = name; self.code = code; self.description = description; self.hidden = hidden; self.commands = commands
            self.events = events; self.classes = classes; self.classExtensions = classExtensions; self.enumerations = enumerations
            self.recordTypes = recordTypes; self.valueTypes = valueTypes
        }
    }

    /// A type as the sdef names it ("text", "document", "list of file"), with whether it is a list.
    public struct TypeReference: Codable, Hashable, Sendable {
        public var name: String
        public var isList: Bool
        public init(_ name: String, isList: Bool = false) { self.name = name; self.isList = isList }
    }

    /// A command: an Apple Event with typed parameters.
    public struct Command: Codable, Hashable, Sendable {
        public var name: String
        /// Eight characters: the event class then the event id ("corecrel").
        public var code: String
        public var description: String?
        public var hidden: Bool
        public var directParameter: Parameter?
        public var parameters: [Parameter]
        public var result: TypeReferences?
        public var cocoaClass: String?

        public init(name: String, code: String, description: String? = nil, hidden: Bool = false, directParameter: Parameter? = nil,
                    parameters: [Parameter] = [], result: TypeReferences? = nil, cocoaClass: String? = nil) {
            self.name = name; self.code = code; self.description = description; self.hidden = hidden
            self.directParameter = directParameter; self.parameters = parameters; self.result = result; self.cocoaClass = cocoaClass
        }

        public var eventClass: FourCC? { FourCC.eventCode(code)?.eventClass }
        public var eventID: FourCC? { FourCC.eventCode(code)?.eventID }
    }

    /// One or more acceptable types, with a description (a result, or a parameter's types).
    public struct TypeReferences: Codable, Hashable, Sendable {
        public var types: [TypeReference]
        public var description: String?
        public init(types: [TypeReference], description: String? = nil) { self.types = types; self.description = description }
    }

    /// A command parameter; the direct parameter has no name.
    public struct Parameter: Codable, Hashable, Sendable {
        /// nil for the direct parameter, which has no label.
        public var name: String?
        public var code: FourCC?
        public var types: [TypeReference]
        public var optional: Bool
        public var description: String?
        public var hidden: Bool
        public var cocoaKey: String?

        public init(name: String?, code: FourCC?, types: [TypeReference], optional: Bool = false, description: String? = nil,
                    hidden: Bool = false, cocoaKey: String? = nil) {
            self.name = name; self.code = code; self.types = types; self.optional = optional; self.description = description
            self.hidden = hidden; self.cocoaKey = cocoaKey
        }
    }

    /// A class of scriptable objects, or an extension of one.
    public struct ClassDefinition: Codable, Hashable, Sendable {
        public var name: String
        public var code: FourCC?
        /// The sdef's own id for the class (TextEdit's "text.ctxt"), which type references may use instead of the name.
        public var id: String?
        public var plural: String?
        public var inherits: String?
        /// For a class extension: the class it extends.
        public var extends: String?
        public var description: String?
        public var hidden: Bool
        public var cocoaClass: String?
        public var properties: [Property]
        public var elements: [Element]
        public var respondsTo: [String]

        public init(name: String, code: FourCC?, id: String? = nil, plural: String? = nil, inherits: String? = nil, extends: String? = nil,
                    description: String? = nil, hidden: Bool = false, cocoaClass: String? = nil, properties: [Property] = [],
                    elements: [Element] = [], respondsTo: [String] = []) {
            self.name = name; self.code = code; self.id = id; self.plural = plural; self.inherits = inherits; self.extends = extends
            self.description = description; self.hidden = hidden; self.cocoaClass = cocoaClass; self.properties = properties
            self.elements = elements; self.respondsTo = respondsTo
        }

        public var pluralName: String { plural ?? name + "s" }
    }

    /// Whether a property or element can be read, written or both.
    public enum Access: String, Codable, Sendable {
        case readOnly = "r", writeOnly = "w", readWrite = "rw"
        public var writable: Bool { self != .readOnly }
    }

    /// A property of a class or record type.
    public struct Property: Codable, Hashable, Sendable {
        public var name: String
        public var code: FourCC?
        public var types: [TypeReference]
        public var access: Access
        public var description: String?
        public var hidden: Bool
        public var cocoaKey: String?

        public init(name: String, code: FourCC?, types: [TypeReference], access: Access = .readWrite, description: String? = nil,
                    hidden: Bool = false, cocoaKey: String? = nil) {
            self.name = name; self.code = code; self.types = types; self.access = access; self.description = description
            self.hidden = hidden; self.cocoaKey = cocoaKey
        }
    }

    /// A kind of object a class contains.
    public struct Element: Codable, Hashable, Sendable {
        public var type: String
        public var access: Access
        public var hidden: Bool
        public var cocoaKey: String?

        public init(type: String, access: Access = .readWrite, hidden: Bool = false, cocoaKey: String? = nil) {
            self.type = type; self.access = access; self.hidden = hidden; self.cocoaKey = cocoaKey
        }
    }

    /// A set of named constants.
    public struct Enumeration: Codable, Hashable, Sendable {
        public var name: String
        public var code: FourCC?
        public var description: String?
        public var hidden: Bool
        public var enumerators: [Enumerator]

        public init(name: String, code: FourCC?, description: String? = nil, hidden: Bool = false, enumerators: [Enumerator]) {
            self.name = name; self.code = code; self.description = description; self.hidden = hidden; self.enumerators = enumerators
        }
    }

    /// One named constant.
    public struct Enumerator: Codable, Hashable, Sendable {
        public var name: String
        public var code: FourCC?
        public var description: String?
        public var hidden: Bool

        public init(name: String, code: FourCC?, description: String? = nil, hidden: Bool = false) {
            self.name = name; self.code = code; self.description = description; self.hidden = hidden
        }
    }

    /// A record with named, typed fields.
    public struct RecordType: Codable, Hashable, Sendable {
        public var name: String
        public var code: FourCC?
        public var description: String?
        public var properties: [Property]

        public init(name: String, code: FourCC?, description: String? = nil, properties: [Property]) {
            self.name = name; self.code = code; self.description = description; self.properties = properties
        }
    }

    /// A simple value type an app defines.
    public struct ValueType: Codable, Hashable, Sendable {
        public var name: String
        public var code: FourCC?
        public var description: String?

        public init(name: String, code: FourCC?, description: String? = nil) { self.name = name; self.code = code; self.description = description }
    }
}
