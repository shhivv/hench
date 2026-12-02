import CoreGraphics
import Foundation
import HostKit

/// Turns recognized lines into elements, as arc-cua's `MacOSOCRProvider.observe` does: one element per line,
/// low-confidence and empty readings dropped, at most `maxElements`.
enum OCRBuilder {
    static func lines(
        from observations: [TextObservation], windowID: UInt32, windowBounds: Rect, imageWidth: Double, imageHeight: Double,
        options: OCROptions
    ) -> [OCRLine] {
        var lines: [OCRLine] = []
        var seen: [String: Int] = [:]
        for observation in observations {
            if lines.count >= options.maxElements { break }
            let text = observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let confidence = observation.confidence
            guard confidence.isFinite, confidence >= options.minConfidence else { continue }
            let box = observation.boundingBox
            guard box.width > 0, box.height > 0 else { continue }
            let pixels = Coordinates.imagePixels(fromVision: box, imageWidth: imageWidth, imageHeight: imageHeight)
            var bounds = Coordinates.global(fromImagePixels: pixels, imageWidth: imageWidth, imageHeight: imageHeight, windowBounds: windowBounds)
            bounds.width = max(1, bounds.width)
            bounds.height = max(1, bounds.height)
            // arc-cua's ids collide only for overlapping readings, which dedupe drops; a suffix keeps a snapshot's ids
            // unique when both are kept.
            var id = OCRIdentity.id(bounds: bounds, windowID: windowID)
            seen[id, default: 0] += 1
            if let count = seen[id], count > 1 { id += "_\(count)" }
            lines.append(OCRLine(
                elementID: id, text: observation.text, name: OCRText.displayName(text), confidence: confidence,
                bounds: bounds, visionBox: box, observation: observation
            ))
        }
        return lines
    }

    static func element(_ line: OCRLine, windowID: UInt32) -> Element {
        var actions: [ActionKind] = [.click, .doubleClick, .rightClick]
        if OCRText.looksLikeTextInput(line.name) { actions.append(.typeText) }
        let box = line.visionBox
        return Element(
            id: line.elementID, role: "visible_text", name: line.name, actions: actions, bounds: line.bounds, source: "ocr",
            metadata: [
                "confidence": .number((line.confidence * 1000).rounded() / 1000),
                "window_id": .number(Double(windowID)),
                "position": .string(OCRText.position(centerX: box.midX, centerY: 1 - box.midY)),
                // arc-cua guards OCR targets by coarse geometry, not spelling; see OCRIdentity.
                "guard": .string(OCRIdentity.semanticGuard(bounds: line.bounds, windowID: windowID)),
            ]
        )
    }
}
