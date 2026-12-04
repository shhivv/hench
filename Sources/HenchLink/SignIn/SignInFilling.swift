import Foundation

/// The browser Hench signs in to sites with, as signing in from the iPhone needs it: what sign-in form its current page
/// has, and a way to fill that form. Hench's background browser is adapted to this; tests use a double.
///
/// The values it is given come from the person's iPhone (Apple Passwords) and are never Claude's to see: an adapter
/// types them into the page and submits it, and keeps, logs or returns none of them.
public protocol SignInFilling: Sendable {
    /// The sign-in form on the browser's current page, if any: its host and which fields it has.
    func signInFields() async -> (host: String, username: Bool, password: Bool, code: Bool)?
    /// Types the values into the form and submits it. Values are never logged or returned. Returns host and title after.
    func fillSignIn(username: String?, password: String?, code: String?) async throws -> (host: String, title: String)
}
