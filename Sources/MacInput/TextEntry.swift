import HostKit
import os

/// The order text entry goes in once accessibility cannot set the value: typing in the background
/// (arc-cua's way), then pasting, then typing in the foreground. A method passes to the next only when it
/// could not start (`private_api_unavailable`), so no text is ever entered twice.
public final class TextEntry: @unchecked Sendable {
    public enum Method: String, Codable, CaseIterable, Sendable { case type, paste, foreground }

    public static let order: [Method] = [.type, .paste, .foreground]

    let background: InputDelivering
    let paste: Paste?
    let foreground: InputDelivering?
    private let logger = HostLog.logger("input")

    /// Text entry over these channels; a nil one is skipped.
    public init(background: InputDelivering, paste: Paste? = nil, foreground: InputDelivering? = nil) {
        self.background = background
        self.paste = paste
        self.foreground = foreground
    }

    /// Enters `text` where the target has key focus, with the first of `methods` that can run.
    public func enter(_ target: InputTarget, text: String, methods: [Method] = TextEntry.order) throws -> ChannelUse {
        var unavailable: HostError?
        for method in methods {
            do {
                switch method {
                case .type: return try background.type(target, text: text)
                case .paste:
                    guard let paste else { continue }
                    return try paste.enter(target, text: text)
                case .foreground:
                    guard let foreground else { continue }
                    return try foreground.type(target, text: text)
                }
            } catch let error as HostError where error.code == .privateAPIUnavailable {
                logger.info("Text entry by \(method.rawValue, privacy: .public) is unavailable; trying the next way")
                unavailable = error
            }
        }
        throw unavailable ?? HostError.unsupported("No text entry method was available for this target")
    }
}
