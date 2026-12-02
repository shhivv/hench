import Foundation

/// A value carried by an Apple Event, built from typed data rather than script text, so nothing a caller
/// passes is ever parsed as code.
public indirect enum AEValue: Hashable, Sendable {
    /// typeNull: "no object", such as the application as a container.
    case null
    /// AppleScript's `missing value`.
    case missing
    case bool(Bool)
    case integer(Int)
    case real(Double)
    case text(String)
    case date(Date)
    case file(URL)
    /// A class or type name, such as `document` in `make new document`.
    case type(FourCC)
    case enumerated(FourCC)
    case list([AEValue])
    case record(AERecord)
    case specifier(ObjectSpecifier)
    /// "end of every tab of window 1": where `make` and `move` put things.
    case insertion(InsertionPosition, ObjectSpecifier)
}

/// A record: fields keyed by four-character codes, then fields with user-defined labels.
public struct AERecord: Hashable, Sendable {
    public var fields: [AEField]
    public var userFields: [AEUserField]

    public init(fields: [AEField] = [], userFields: [AEUserField] = []) {
        self.fields = fields
        self.userFields = userFields
    }
}

/// A keyword and its value, in a record or an event's parameters.
public struct AEField: Hashable, Sendable {
    public var key: FourCC
    public var value: AEValue
    public init(_ key: FourCC, _ value: AEValue) { self.key = key; self.value = value }
}

/// A record field with a user label instead of a keyword.
public struct AEUserField: Hashable, Sendable {
    public var label: String
    public var value: AEValue
    public init(_ label: String, _ value: AEValue) { self.label = label; self.value = value }
}

/// Where `make`, `move` and `duplicate` put an object, relative to another.
public enum InsertionPosition: String, Codable, CaseIterable, Sendable {
    case beginning, end, before, after

    public var code: FourCC {
        switch self {
        case .beginning: return "bgng"
        case .end: return "end "
        case .before: return "befo"
        case .after: return "afte"
        }
    }

    public init?(code: FourCC) {
        guard let match = InsertionPosition.allCases.first(where: { $0.code == code }) else { return nil }
        self = match
    }
}

/// One Apple Event to send: what a generated tool call, a browser helper or a caller builds.
public struct AppleEventRequest: Hashable, Sendable {
    public var eventClass: FourCC
    public var eventID: FourCC
    /// Parameters in order; the direct parameter has the key `----`.
    public var parameters: [AEField]
    /// The command's name in its dictionary, for logs and the ledger.
    public var name: String?
    /// The command only reads (get, count, exists): nothing to record in the ledger.
    public var readOnly: Bool

    public init(eventClass: FourCC, eventID: FourCC, parameters: [AEField] = [], name: String? = nil, readOnly: Bool = false) {
        self.eventClass = eventClass
        self.eventID = eventID
        self.parameters = parameters
        self.name = name
        self.readOnly = readOnly
    }

    /// The standard `get` event for one object or property.
    public static func get(_ specifier: ObjectSpecifier) -> AppleEventRequest {
        AppleEventRequest(eventClass: "core", eventID: "getd", parameters: [AEField(.directObject, .specifier(specifier))], name: "get", readOnly: true)
    }

    /// The standard `set` event.
    public static func set(_ specifier: ObjectSpecifier, to value: AEValue) -> AppleEventRequest {
        AppleEventRequest(eventClass: "core", eventID: "setd", parameters: [AEField(.directObject, .specifier(specifier)), AEField("data", value)], name: "set")
    }

    public var code: String { eventClass.string + eventID.string }
}
