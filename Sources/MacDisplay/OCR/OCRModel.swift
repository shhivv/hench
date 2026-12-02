import CoreGraphics
import Foundation
import HostKit

/// One line of text as a recognizer read it. Vision's `VNRecognizedTextObservation` is one; tests use their own.
public protocol TextObservation {
    /// The best reading of the line, as recognized.
    var text: String { get }
    var confidence: Double { get }
    /// Normalized to the image (0…1), bottom-left origin, as Vision reports it.
    var boundingBox: CGRect { get }
    /// The normalized box of part of `text`, when the recognizer can place it.
    func boundingBox(for range: Range<String.Index>) -> CGRect?
}

/// How OCR reads a window. The defaults are arc-cua's.
public struct OCROptions: Sendable, Hashable {
    public enum Level: String, Sendable, Hashable { case accurate, fast }
    public var level: Level
    public var minConfidence: Double
    /// Smallest text to read, as a fraction of the image height.
    public var minimumTextHeight: Double
    public var maxElements: Int
    public var usesLanguageCorrection: Bool
    /// Pixels per point to read at: `.nominal` (one pixel per point, as arc-cua) or the display's own.
    public var resolution: CaptureResolution

    public init(level: Level = .accurate, minConfidence: Double = 0.45, minimumTextHeight: Double = 0.006, maxElements: Int = 160,
                usesLanguageCorrection: Bool = false, resolution: CaptureResolution = .nominal) {
        self.level = level; self.minConfidence = minConfidence; self.minimumTextHeight = minimumTextHeight
        self.maxElements = maxElements; self.usesLanguageCorrection = usesLanguageCorrection; self.resolution = resolution
    }
}

/// One line OCR kept, with where it is on screen.
public struct OCRLine: @unchecked Sendable {
    public let elementID: String
    /// The reading as recognized; `name` is what elements show.
    public let text: String
    public let name: String
    public let confidence: Double
    /// Global points.
    public let bounds: Rect
    let visionBox: CGRect
    let observation: TextObservation?
}

/// The text OCR read in one window image.
public struct OCRResult: @unchecked Sendable {
    public let windowID: UInt32
    public let windowBounds: Rect
    public let imageWidth: Int
    public let imageHeight: Int
    public let lines: [OCRLine]
    /// The lines as elements (role "visible_text", source "ocr"), in reading order.
    public let elements: [Element]
    public let capturedAtMs: Int64
    /// Time spent recognizing, not capturing.
    public let elapsedMs: Double
}

/// A place in a window where text was found.
public struct OCRMatch: Codable, Hashable, Sendable {
    /// The OCR element of the line the text is in.
    public let elementID: String
    /// The whole line's text.
    public let line: String
    /// The part of the line that matched, as recognized.
    public let matched: String
    public let confidence: Double
    /// Global points of the matched text, or of the line when the recognizer could not place the part.
    public let bounds: Rect
    public let lineBounds: Rect
    /// The whole line is the text, ignoring case and punctuation.
    public let exact: Bool
}
