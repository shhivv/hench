import CoreGraphics
import Foundation

/// Whether the login session's screen is locked. While it is, every app's windows read through accessibility as
/// the application element itself, so a missing window is the lock, not the app.
enum ScreenLock {
    static var isLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
    }
}
