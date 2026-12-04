import CoreGraphics
import Foundation
import HostEngine
import HostKit
import ImageIO
import MacDisplay
import MacSystem
import UniformTypeIdentifiers

/// A picture of the page in Hench's browser, for the live view: a JPEG at most `maxSide` on its long side, its size,
/// and the page's title.
public typealias BrowserPicture = @Sendable (_ maxSide: Int, _ quality: Double) async -> (jpeg: Data, width: Int, height: Int, title: String)?

/// Pictures of a Mac window for the phone: the live view and approvals.
enum WindowFrames {
    struct Frame {
        let jpeg: Data
        let width: Int
        let height: Int
        let title: String
    }

    /// The window to show for an app: the given one when it still exists, else the app's frontmost normal window.
    static func window(pid: Int32?, windowID: UInt32?) -> UInt32? {
        if let windowID, WindowServer.window(windowID) != nil { return windowID }
        guard let pid else { return nil }
        return WindowServer.windows(of: pid).first?.windowID
    }

    /// The window as a JPEG at most `maxSide` points on its long side, or nil when it can't be captured (no Screen
    /// Recording permission, minimized, closed).
    static func capture(windowID: UInt32, maxSide: Int, quality: Double) async -> Frame? {
        guard let captured = try? await WindowCapture.image(windowID: windowID, resolution: .nominal) else { return nil }
        let image = captured.image
        let longest = max(image.width, image.height)
        let scale = longest > maxSide ? Double(maxSide) / Double(longest) : 1
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let scaled = scale < 1 ? resize(image, width: width, height: height) : image,
              let jpeg = encodeJPEG(scaled, quality: quality) else { return nil }
        return Frame(jpeg: jpeg, width: width, height: height, title: WindowServer.window(windowID)?.title ?? "")
    }

    static func resize(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// How an approval reads on the phone: a question about what will happen ("Send in Mail?").
enum ApprovalText {
    /// The risk that names the question, most serious first.
    static func leadingRisk(_ risks: [String]) -> String? {
        ["purchase", "delete", "send", "close"].first { risks.contains($0) } ?? risks.first
    }

    static func title(risks: [String], app: String?, op: String? = nil) -> String {
        // A shortcut on the iPhone names no risk of its own: it is asked about because it may do anything.
        if risks.isEmpty, op.map(StepDescriber.bareName) == PhoneOperations.open { return "Run a shortcut on your iPhone?" }
        let verb: String
        switch leadingRisk(risks) {
        case "purchase": verb = "Buy"
        case "delete": verb = "Delete"
        case "send": verb = "Send"
        case "close": verb = "Close"
        default: verb = "Allow this"
        }
        guard let app, !app.isEmpty else { return "\(verb)?" }
        return "\(verb) in \(app)?"
    }

    static func detail(subject: ApprovalSubject?, op: String?, windowTitle: String?) -> String? {
        let place = windowTitle.flatMap { $0.isEmpty ? nil : " in “\(StepDescriber.trim($0, 50))”" } ?? ""
        if let action = subject?.action, !action.isEmpty { return StepDescriber.trim(action, 300) }
        if let control = subject?.control, !control.isEmpty { return "Clicks “\(StepDescriber.trim(control, 50))”\(place)" }
        if let chord = subject?.chord, !chord.isEmpty { return "Presses \(StepDescriber.chord(chord))\(place)" }
        switch op {
        case "app_quit": return "Quits \(subject?.appName ?? "the app")"
        case "run_command": return "Chooses a menu command\(place)"
        default: return op.map { "\(StepDescriber.bareName($0).replacingOccurrences(of: "_", with: " ").capitalizedFirst)\(place)" }
        }
    }
}
