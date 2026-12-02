import Foundation

/// Names for four-character codes and back, as an app's scripting dictionary defines them.
public protocol TermNaming: Sendable {
    func className(for code: FourCC) -> String?
    func pluralClassName(for code: FourCC) -> String?
    func propertyName(for code: FourCC) -> String?
    func enumeratorName(for code: FourCC) -> String?
    /// A class by its singular or plural name, case-insensitive.
    func classCode(named name: String) -> FourCC?
    /// A property by name, looked up in `inClass` (with its ancestors) first when given.
    func propertyCode(named name: String, inClass: FourCC?) -> FourCC?
    /// An enumerator by name, within one enumeration when given.
    func enumeratorCode(named name: String, inEnumeration: String?) -> FourCC?
    /// The class a property's value belongs to, when it is an object ("current tab" of a window is a tab).
    func propertyClass(_ code: FourCC, inClass: FourCC?) -> FourCC?
}

/// The terms of the standard suites (Cocoa's Standard and Text suites and AppleScript's own types),
/// used when no app dictionary is at hand and as the fallback behind one.
public struct StandardTerms: TermNaming {
    public static let shared = StandardTerms()

    static let classes: [(String, FourCC)] = [
        ("application", "capp"), ("window", "cwin"), ("document", "docu"), ("item", "cobj"), ("file", "file"),
        ("folder", "cfol"), ("disk", "cdis"), ("text", "ctxt"), ("character", "cha "), ("word", "cwor"),
        ("paragraph", "cpar"), ("attribute run", "catr"), ("attachment", "atts"), ("color", "colr"),
        ("print settings", "pset"),
        // AppleScript's value types, as they come back in `class` properties and type descriptors.
        ("text", "utxt"), ("text", "TEXT"), ("integer", "long"), ("real", "doub"), ("number", "nmbr"),
        ("boolean", "bool"), ("date", "ldt "), ("list", "list"), ("record", "reco"), ("alias", "alis"),
        ("file", "furl"), ("type", "type"), ("constant", "enum"), ("specifier", "obj "), ("missing value", "msng"),
    ]

    static let properties: [(String, FourCC)] = [
        ("name", "pnam"), ("index", "pidx"), ("id", "ID  "), ("class", "pcls"), ("properties", "pALL"),
        ("bounds", "pbnd"), ("visible", "pvis"), ("frontmost", "pisf"), ("version", "vers"), ("modified", "imod"),
        ("path", "ppth"), ("text", "ctxt"), ("color", "colr"), ("font", "font"), ("size", "ptsz"),
        ("document", "docu"), ("file", "file"), ("miniaturized", "pmnd"), ("zoomed", "pzum"),
        ("closeable", "hclb"), ("miniaturizable", "ismn"), ("resizable", "prsz"), ("zoomable", "iszm"),
        ("modal", "pmod"), ("titled", "ptit"), ("floating", "isfl"), ("URL", "pURL"), ("contents", "pcnt"),
    ]

    static let enumerators: [(String, FourCC)] = [("yes", "yes "), ("no", "no  "), ("ask", "ask ")]

    private let classByCode: [FourCC: String]
    private let classByName: [String: FourCC]
    private let propertyByCode: [FourCC: String]
    private let propertyByName: [String: FourCC]
    private let enumeratorByCode: [FourCC: String]
    private let enumeratorByName: [String: FourCC]

    public init() {
        classByCode = Dictionary(StandardTerms.classes.map { ($0.1, $0.0) }, uniquingKeysWith: { first, _ in first })
        classByName = Dictionary(StandardTerms.classes.map { ($0.0.lowercased(), $0.1) }, uniquingKeysWith: { first, _ in first })
        propertyByCode = Dictionary(StandardTerms.properties.map { ($0.1, $0.0) }, uniquingKeysWith: { first, _ in first })
        propertyByName = Dictionary(StandardTerms.properties.map { ($0.0.lowercased(), $0.1) }, uniquingKeysWith: { first, _ in first })
        enumeratorByCode = Dictionary(StandardTerms.enumerators.map { ($0.1, $0.0) }, uniquingKeysWith: { first, _ in first })
        enumeratorByName = Dictionary(StandardTerms.enumerators.map { ($0.0, $0.1) }, uniquingKeysWith: { first, _ in first })
    }

    public func className(for code: FourCC) -> String? { classByCode[code] }
    public func pluralClassName(for code: FourCC) -> String? { classByCode[code].map { $0 + "s" } }
    public func propertyName(for code: FourCC) -> String? { propertyByCode[code] }
    public func enumeratorName(for code: FourCC) -> String? { enumeratorByCode[code] }

    public func classCode(named name: String) -> FourCC? {
        let key = name.lowercased()
        if let code = classByName[key] { return code }
        if key.hasSuffix("s") { return classByName[String(key.dropLast())] }
        return nil
    }

    public func propertyCode(named name: String, inClass: FourCC?) -> FourCC? { propertyByName[name.lowercased()] }

    public func enumeratorCode(named name: String, inEnumeration: String?) -> FourCC? { enumeratorByName[name.lowercased()] }

    public func propertyClass(_ code: FourCC, inClass: FourCC?) -> FourCC? { code == "docu" ? "docu" : nil }
}

/// Raw-code spellings, «class xxxx», «property xxxx» and «constant xxxx», used for codes no dictionary names.
/// Callers may send them back, so every code round-trips even without a dictionary.
enum RawTerm {
    static func `class`(_ code: FourCC) -> String { "«class \(code.string)»" }
    static func property(_ code: FourCC) -> String { "«property \(code.string)»" }
    static func constant(_ code: FourCC) -> String { "«constant \(code.string)»" }

    /// The code inside «class xxxx», «property xxxx» or «constant xxxx», if the text is one of those.
    static func code(in text: String) -> FourCC? {
        for prefix in ["«class ", "«property ", "«constant "] where text.hasPrefix(prefix) && text.hasSuffix("»") {
            let inner = String(text.dropFirst(prefix.count).dropLast())
            return FourCC(inner)
        }
        return nil
    }
}

extension TermNaming {
    func classLabel(_ code: FourCC) -> String { className(for: code) ?? RawTerm.class(code) }
    func pluralLabel(_ code: FourCC) -> String { pluralClassName(for: code) ?? RawTerm.class(code) }
    func propertyLabel(_ code: FourCC) -> String { propertyName(for: code) ?? RawTerm.property(code) }
    func enumeratorLabel(_ code: FourCC) -> String { enumeratorName(for: code) ?? RawTerm.constant(code) }

    /// A class code from a name or a raw «class xxxx» spelling.
    func resolveClass(_ name: String) -> FourCC? { RawTerm.code(in: name) ?? classCode(named: name) }

    func resolveProperty(_ name: String, inClass: FourCC?) -> FourCC? {
        RawTerm.code(in: name) ?? propertyCode(named: name, inClass: inClass)
    }
}
