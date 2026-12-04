import HenchBrowser
import Foundation

/// Hench's own browser as signing in from the iPhone fills it: the sign-in form on its page, and filling that form. The
/// browser needs no screen, so this works while the computer is locked. It passes the values straight to the browser,
/// which types them into the page as script arguments and keeps them out of everything it returns or logs.
public struct BrowserSignIn: SignInFilling {
    private let browser: @Sendable @MainActor () -> HenchBrowser

    public init(browser: @escaping @Sendable @MainActor () -> HenchBrowser = { HenchBrowser.shared }) {
        self.browser = browser
    }

    public func signInFields() async -> (host: String, username: Bool, password: Bool, code: Bool)? {
        let browser = await browser()
        guard let form = await browser.signInFields() else { return nil }
        return (form.host, form.username != nil, form.password != nil, form.code != nil)
    }

    public func fillSignIn(username: String?, password: String?, code: String?) async throws -> (host: String, title: String) {
        let browser = await browser()
        return try await browser.fillSignIn(username: username, password: password, code: code)
    }
}
