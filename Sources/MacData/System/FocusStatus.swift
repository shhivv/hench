import Foundation
import Intents

/// Whether a Focus (Do Not Disturb included) is on. macOS shares this only through INFocusStatusCenter, and
/// only with apps the user has allowed to see it; the host never asks, so without that it reports unknown.
public struct FocusState: Codable, Hashable, Sendable {
    /// nil when it cannot be read.
    public var focused: Bool?
    /// not_determined, restricted, denied or authorized.
    public var authorization: String
}

extension SystemState {
    /// The Focus state, if the user has let the host see it.
    public static func focus() -> FocusState {
        let center = INFocusStatusCenter.default
        let authorization: String
        switch center.authorizationStatus {
        case .notDetermined: authorization = "not_determined"
        case .restricted: authorization = "restricted"
        case .denied: authorization = "denied"
        case .authorized: authorization = "authorized"
        @unknown default: authorization = "unknown"
        }
        return FocusState(focused: authorization == "authorized" ? center.focusStatus.isFocused : nil, authorization: authorization)
    }
}
