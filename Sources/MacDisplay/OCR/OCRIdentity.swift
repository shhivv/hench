import CryptoKit
import Foundation
import HostKit

/// Ids and guards for OCR elements from coarse geometry, not spelling, so a region keeps its id when Vision
/// reads it slightly differently between observations. Byte-for-byte arc-cua's `_ocr_id` and `_ocr_guard`.
public enum OCRIdentity {
    /// The element id: "ocr_" and 14 hex digits of SHA-1 of the spatial key.
    public static func id(bounds: Rect, windowID: UInt32) -> String {
        let digest = Insecure.SHA1.hash(data: Data(key(bounds: bounds, windowID: windowID).utf8))
        return "ocr_" + String(hex(digest).prefix(14))
    }

    /// The semantic guard: 20 hex digits of SHA-256 of the spatial key.
    public static func semanticGuard(bounds: Rect, windowID: UInt32) -> String {
        HostHash.hex(key(bounds: bounds, windowID: windowID), length: 20)
    }

    /// Python's `repr` of `(window_id, round(cx / 12), round(cy / 8), round(w / 8), round(h / 8))`.
    static func key(bounds: Rect, windowID: UInt32) -> String {
        let center = bounds.center
        let parts = [Int(windowID), pyRound(center.x / 12), pyRound(center.y / 8), pyRound(bounds.width / 8), pyRound(bounds.height / 8)]
        return "(" + parts.map(String.init).joined(separator: ", ") + ")"
    }

    /// Python 3's `round`: halves go to the even neighbour.
    static func pyRound(_ value: Double) -> Int {
        Int(value.rounded(.toNearestOrEven))
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
