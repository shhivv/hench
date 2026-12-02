import CoreGraphics
import CoreText
import Foundation
import HostKit

extension OCR {
    /// Reads a small rendered line so Vision loads its text models. Blocks; call it off the main thread at startup.
    /// The first read in a process otherwise pays the load (about 0.1 s), and the first after the system's model
    /// cache is rebuilt took 24 s here, longer than any action should wait.
    public static func prewarm(options: OCROptions = OCROptions()) {
        guard let image = sampleLine() else { return }
        let started = HostClock.nowMs()
        _ = try? recognize(image, windowID: 0, windowBounds: Rect(x: 0, y: 0, width: Double(image.width), height: Double(image.height)), options: options)
        log.info("Vision text models ready in \(HostClock.elapsedMs(since: started)) ms")
    }

    /// Dark text on white: an image with nothing to read may not load the recognizer.
    static func sampleLine() -> CGImage? {
        guard let context = CGContext(data: nil, width: 240, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 48))
        let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 24, nil),
                          kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
        guard let text = CFAttributedStringCreate(nil, "Third Hand 42" as CFString, attributes) else { return nil }
        context.textPosition = CGPoint(x: 10, y: 15)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return context.makeImage()
    }
}
