import Foundation
import HostKit

/// A four-character code (OSType): an Apple Event class or id, a keyword, a type or an enumerator.
public struct FourCC: RawRepresentable, Hashable, Sendable, Codable, Comparable, CustomStringConvertible, ExpressibleByStringLiteral {
    public let rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue }

    /// From four Mac Roman characters ("docu"), as sdef files and AppleScript write codes, or from "0x" and eight hex digits.
    public init?(_ text: String) {
        if text.hasPrefix("0x") || text.hasPrefix("0X") {
            guard text.count == 10, let value = UInt32(text.dropFirst(2), radix: 16) else { return nil }
            self.rawValue = value
            return
        }
        guard let bytes = text.data(using: .macOSRoman), bytes.count == 4 else { return nil }
        self.rawValue = bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }

    public init(stringLiteral value: String) {
        guard let code = FourCC(value) else { preconditionFailure("Not a four-character code: \(value)") }
        self = code
    }

    /// Splits an eight-character command code ("corecrel") into its event class and event id.
    public static func eventCode(_ text: String) -> (eventClass: FourCC, eventID: FourCC)? {
        if text.hasPrefix("0x") || text.hasPrefix("0X") {
            guard text.count == 18, let value = UInt64(text.dropFirst(2), radix: 16) else { return nil }
            return (FourCC(rawValue: UInt32(value >> 32)), FourCC(rawValue: UInt32(value & 0xFFFF_FFFF)))
        }
        guard let bytes = text.data(using: .macOSRoman), bytes.count == 8 else { return nil }
        let first = bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let second = bytes.suffix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return (FourCC(rawValue: first), FourCC(rawValue: second))
    }

    public var bytes: [UInt8] { [24, 16, 8, 0].map { UInt8((rawValue >> UInt32($0)) & 0xFF) } }

    /// The code as text. Mac Roman decodes every byte, so this round-trips through `init?(_:)`.
    public var string: String { String(data: Data(bytes), encoding: .macOSRoman) ?? hex }

    public var hex: String { String(format: "0x%08X", rawValue) }

    /// Whether every byte is printable ASCII, so the code can be written inside «class xxxx» in AppleScript source.
    public var isPlainASCII: Bool { bytes.allSatisfy { $0 >= 0x20 && $0 < 0x7F } }

    public var description: String { string }

    public static func < (lhs: FourCC, rhs: FourCC) -> Bool { lhs.rawValue < rhs.rawValue }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let code = FourCC(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a four-character code: \(text)"))
        }
        self = code
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}

/// Codes the module uses by name, so the Apple Event code reads as what it means.
public extension FourCC {
    static let wildcard: FourCC = "****"
    static let directObject: FourCC = "----"
    static let null: FourCC = "null"
    static let missingValue: FourCC = "msng"
    // Object specifier records.
    static let objectSpecifier: FourCC = "obj "
    static let desiredClass: FourCC = "want"
    static let container: FourCC = "from"
    static let keyForm: FourCC = "form"
    static let keyData: FourCC = "seld"
    static let property: FourCC = "prop"
    static let formIndex: FourCC = "indx"
    static let formName: FourCC = "name"
    static let formUniqueID: FourCC = "ID  "
    static let formTest: FourCC = "test"
    static let formRange: FourCC = "rang"
    static let formRelative: FourCC = "rele"
    static let absoluteOrdinal: FourCC = "abso"
    static let examined: FourCC = "exmn"
    static let currentContainer: FourCC = "ccnt"
    static let rangeStart: FourCC = "star"
    static let rangeStop: FourCC = "stop"
    // Tests in whose clauses.
    static let comparison: FourCC = "cmpd"
    static let comparisonOperator: FourCC = "relo"
    static let object1: FourCC = "obj1"
    static let object2: FourCC = "obj2"
    static let logical: FourCC = "logi"
    static let logicalOperator: FourCC = "logc"
    static let logicalTerms: FourCC = "term"
    // Insertion locations.
    static let insertionLocation: FourCC = "insl"
    static let insertionObject: FourCC = "kobj"
    static let insertionPosition: FourCC = "kpos"
    // Records.
    static let userFields: FourCC = "usrf"
    static let classKey: FourCC = "pcls"
    // Reply parameters.
    static let errorNumber: FourCC = "errn"
    static let errorString: FourCC = "errs"
    static let offendingObject: FourCC = "erob"
}
