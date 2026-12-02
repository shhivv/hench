import CoreGraphics
import Foundation
import HostKit
import Vision

/// Reads the text in a window with Vision, as arc-cua's `MacOSOCRProvider` does, and finds text in it.
public enum OCR {
    /// The text in a window image. `windowBounds` are the global bounds the image covers.
    public static func recognize(_ image: CGImage, windowID: UInt32, windowBounds: Rect, options: OCROptions = OCROptions()) throws -> OCRResult {
        let started = HostClock.nowMs()
        let width = Double(image.width), height = Double(image.height)
        guard width > 0, height > 0 else { throw HostError(.internalError, "The window image has no pixels") }
        let observations: [TextObservation] = try autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = options.level == .fast ? .fast : .accurate
            request.usesLanguageCorrection = options.usesLanguageCorrection
            request.minimumTextHeight = Float(options.minimumTextHeight)
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            } catch {
                throw HostError(.internalError, "Vision could not read the window: \(error.localizedDescription)")
            }
            return (request.results ?? []).compactMap { observation in
                observation.topCandidates(1).first.map { VisionLine(observation: observation, candidate: $0) }
            }
        }
        return result(from: observations, windowID: windowID, windowBounds: windowBounds, imageWidth: image.width, imageHeight: image.height,
                      options: options, elapsedMs: HostClock.elapsedMs(since: started))
    }

    /// Captures the window (it must be on a display, the user's or the virtual one) and reads it.
    public static func observe(windowID: UInt32, options: OCROptions = OCROptions()) async throws -> OCRResult {
        let capture = try await WindowCapture.image(windowID: windowID, resolution: options.resolution)
        // Vision blocks for tens to hundreds of milliseconds; keep it off the cooperative pool.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try recognize(capture.image, windowID: windowID, windowBounds: capture.windowBounds, options: options) })
            }
        }
    }

    /// `observe`, for synchronous callers, waiting at most `timeout` seconds.
    public static func observe(windowID: UInt32, options: OCROptions = OCROptions(), timeout: Double) throws -> OCRResult {
        try SyncBridge.wait(timeout: timeout) { try await observe(windowID: windowID, options: options) }
    }

    /// Where `text` appears in the window, best first: whole-line matches, then by confidence.
    public static func find(_ text: String, windowID: UInt32, options: OCROptions = OCROptions()) async throws -> [OCRMatch] {
        find(text, in: try await observe(windowID: windowID, options: options))
    }

    /// Where `text` appears among lines already read. Matching ignores case, punctuation and spacing.
    public static func find(_ text: String, in result: OCRResult) -> [OCRMatch] {
        let query = OCRText.normalized(text)
        guard !query.isEmpty else { return [] }
        var matches: [(Int, OCRMatch)] = []
        for (index, line) in result.lines.enumerated() {
            let (normalized, sources) = OCRText.mapped(line.text)
            guard let found = normalized.range(of: query) else { continue }
            var bounds = line.bounds
            var matched = line.name
            if normalized.count == sources.count {
                let start = normalized.distance(from: normalized.startIndex, to: found.lowerBound)
                let end = normalized.distance(from: normalized.startIndex, to: found.upperBound)
                let raw = sources[start].lowerBound..<sources[end - 1].upperBound
                matched = String(line.text[raw])
                if let box = line.observation?.boundingBox(for: raw), box.width > 0, box.height > 0 {
                    let pixels = Coordinates.imagePixels(fromVision: box, imageWidth: Double(result.imageWidth), imageHeight: Double(result.imageHeight))
                    bounds = Coordinates.global(fromImagePixels: pixels, imageWidth: Double(result.imageWidth),
                                                imageHeight: Double(result.imageHeight), windowBounds: result.windowBounds)
                }
            }
            matches.append((index, OCRMatch(
                elementID: line.elementID, line: line.name, matched: matched, confidence: line.confidence, bounds: bounds,
                lineBounds: line.bounds, exact: normalized == query
            )))
        }
        return matches.sorted { a, b in
            if a.1.exact != b.1.exact { return a.1.exact }
            if a.1.confidence != b.1.confidence { return a.1.confidence > b.1.confidence }
            return a.0 < b.0
        }.map(\.1)
    }

    /// Lines and elements from recognized observations; how `recognize` builds its result, open to tests.
    public static func result(
        from observations: [TextObservation], windowID: UInt32, windowBounds: Rect, imageWidth: Int, imageHeight: Int,
        options: OCROptions = OCROptions(), elapsedMs: Double = 0
    ) -> OCRResult {
        let lines = OCRBuilder.lines(from: observations, windowID: windowID, windowBounds: windowBounds, imageWidth: Double(imageWidth),
                                     imageHeight: Double(imageHeight), options: options)
        return OCRResult(
            windowID: windowID, windowBounds: windowBounds, imageWidth: imageWidth, imageHeight: imageHeight, lines: lines,
            elements: lines.map { OCRBuilder.element($0, windowID: windowID) }, capturedAtMs: HostClock.epochMs(), elapsedMs: elapsedMs
        )
    }
}

/// Vision's reading of one line, top candidate only.
private struct VisionLine: TextObservation {
    let observation: VNRecognizedTextObservation
    let candidate: VNRecognizedText

    var text: String { candidate.string }
    var confidence: Double { Double(candidate.confidence) }
    var boundingBox: CGRect { observation.boundingBox }

    func boundingBox(for range: Range<String.Index>) -> CGRect? {
        (try? candidate.boundingBox(for: range))?.boundingBox
    }
}
