import Foundation

/// A reference to objects inside an app, such as "tab 2 of window 1" or "every message whose subject contains X".
/// Built from structured parts (never from text), then sent as an Apple Event object specifier.
public indirect enum ObjectSpecifier: Hashable, Sendable {
    /// The application itself: the root every path starts from.
    case application
    /// The object a `whose` test is looking at ("it").
    case examined
    /// Elements of a class inside a container, picked by a key form.
    case element(FourCC, ElementKey, of: ObjectSpecifier)
    /// A property of a container.
    case property(FourCC, of: ObjectSpecifier)

    /// The innermost class this specifier picks, when it names one.
    public var elementClass: FourCC? {
        if case .element(let code, _, _) = self { return code }
        return nil
    }

    public var container: ObjectSpecifier? {
        switch self {
        case .application, .examined: return nil
        case .element(_, _, let container), .property(_, let container): return container
        }
    }

    /// This specifier's property.
    public func property(_ code: FourCC) -> ObjectSpecifier { .property(code, of: self) }

    /// Elements inside this specifier.
    public func element(_ code: FourCC, _ key: ElementKey) -> ObjectSpecifier { .element(code, key, of: self) }
}

/// How elements are picked from their container.
public indirect enum ElementKey: Hashable, Sendable {
    /// 1-based; negative counts from the end.
    case index(Int)
    case name(String)
    case id(AEValue)
    case ordinal(Ordinal)
    /// From one index to another, inclusive.
    case range(Int, Int)
    case test(TestClause)
    /// The element just before or after the container.
    case relative(RelativePosition)
}

public enum Ordinal: String, Codable, CaseIterable, Sendable {
    case first, last, middle, any, every

    public var code: FourCC {
        switch self {
        case .first: return "firs"
        case .last: return "last"
        case .middle: return "midd"
        case .any: return "any "
        case .every: return "all "
        }
    }

    public init?(code: FourCC) {
        guard let match = Ordinal.allCases.first(where: { $0.code == code }) else { return nil }
        self = match
    }
}

public enum RelativePosition: String, Codable, CaseIterable, Sendable {
    case next, previous

    public var code: FourCC { self == .next ? "next" : "prev" }
}

/// A `whose` clause.
public indirect enum TestClause: Hashable, Sendable {
    /// `left` is usually a property of `.examined`, such as the subject of the message being tested.
    case compare(ObjectSpecifier, Comparison, AEValue)
    case and([TestClause])
    case or([TestClause])
    case not(TestClause)
}

public enum Comparison: String, Codable, CaseIterable, Sendable {
    case equals, contains
    case beginsWith = "begins_with", endsWith = "ends_with"
    case greaterThan = "greater_than", greaterThanOrEqual = "greater_than_or_equal"
    case lessThan = "less_than", lessThanOrEqual = "less_than_or_equal"

    public var code: FourCC {
        switch self {
        case .equals: return "=   "
        case .contains: return "cont"
        case .beginsWith: return "bgwt"
        case .endsWith: return "ends"
        case .greaterThan: return ">   "
        case .greaterThanOrEqual: return ">=  "
        case .lessThan: return "<   "
        case .lessThanOrEqual: return "<=  "
        }
    }

    public init?(code: FourCC) {
        guard let match = Comparison.allCases.first(where: { $0.code == code }) else { return nil }
        self = match
    }

    /// How AppleScript writes the operator.
    public var phrase: String {
        switch self {
        case .equals: return "is"
        case .contains: return "contains"
        case .beginsWith: return "begins with"
        case .endsWith: return "ends with"
        case .greaterThan: return ">"
        case .greaterThanOrEqual: return "≥"
        case .lessThan: return "<"
        case .lessThanOrEqual: return "≤"
        }
    }
}
