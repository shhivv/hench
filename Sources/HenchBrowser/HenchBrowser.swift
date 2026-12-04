import AppKit
import Foundation
import HostKit
import WebKit

/// Hench's own browser: one WebKit page inside the Hench app, with its own sign-ins (kept across launches, apart from
/// Safari's and Chrome's). Claude reads and acts on it through the `web_*` operations, with nobody looking and while
/// the computer is locked: it is never on screen unless the person opens it (`show()`), to sign in to a site.
@MainActor
public final class HenchBrowser: NSObject {
    /// The one in the app, made on first use.
    public static var shared: HenchBrowser { sharedBrowser ?? { let made = HenchBrowser(); sharedBrowser = made; return made }() }
    private static var sharedBrowser: HenchBrowser?

    /// The page as Hench reads it.
    public struct Page: Sendable, Equatable {
        public var text: String
        /// The line to read from next, when there is more.
        public var next: Int?
        public var title: String
        public var url: String
        public var scrollY: Int
        public var viewport: Int
        public var height: Int
        /// The page asks to sign in (it shows a password field): its host.
        public var signIn: String?
    }

    /// What a ref is, read before acting on it (for the policy engine and the step shown).
    public struct Control: Sendable, Equatable {
        public var role: String
        public var name: String
        public var secret: Bool
        public var submits: Bool
        public var form: String
        public var submitLabel: String
        public var disabled: Bool
        public var isSelect: Bool
        public var isTextField: Bool
    }

    /// The JavaScript world Hench's page script runs in, apart from the page's own.
    static let world = WKContentWorld.world(name: "hench")
    /// Hench's own sign-ins, apart from the app's other web content.
    static let storeID = UUID(uuidString: "6F1B2D7C-5A4E-4B8F-9C3D-AE40B0B5E001")!
    static let viewport = NSSize(width: 1280, height: 860)
    static let barHeight: CGFloat = 38

    public let webView: WKWebView
    private let window: BrowserWindow
    private let bar: BrowserBar
    /// A page that is loading, and the navigations seen since launch, so actions can wait for what they started.
    private var navigations = 0
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    private var lastError: String?
    /// What the page asked in an alert or confirm since the last action (answered at once: OK, or Cancel).
    private var dialogs: [String] = []
    /// Shown for the person (to sign in), rather than off screen.
    public private(set) var isShown = false

    /// `persistent` false keeps nothing between runs (tests).
    public init(persistent: Bool = true) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = persistent ? WKWebsiteDataStore(forIdentifier: Self.storeID) : .nonPersistent()
        // Pages keep running with nobody looking: no throttled timers, no suspended page.
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        webView = WKWebView(frame: NSRect(origin: .zero, size: Self.viewport), configuration: configuration)
        // WebKit treats a page in a window that can't be seen as hidden; Hench's browser is meant to work unseen.
        // A private WebKit setting (WKWebViewPrivate.h), used only when this WebKit has it.
        let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if webView.responds(to: occlusion), let method = webView.method(for: occlusion) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(method, to: Setter.self)(webView, occlusion, false)
        }
        bar = BrowserBar(frame: NSRect(x: 0, y: Self.viewport.height, width: Self.viewport.width, height: Self.barHeight))
        let content = NSView(frame: NSRect(x: 0, y: 0, width: Self.viewport.width, height: Self.viewport.height + Self.barHeight))
        webView.autoresizingMask = [.width, .height]
        bar.autoresizingMask = [.width, .minYMargin]
        content.addSubview(webView)
        content.addSubview(bar)
        window = BrowserWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = content
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        bar.browser = self
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.title = "Hench’s Browser"
        window.isExcludedFromWindowsMenu = true
        hide()
    }

    // MARK: Showing it, to sign in

    /// Shows the browser in a window, for the person to sign in to a site (Hench texts them when one needs it).
    public func show(_ url: URL? = nil) {
        if let url { load(url) }
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        window.collectionBehavior = []
        window.isExcludedFromWindowsMenu = false
        window.level = .normal
        window.offScreen = false
        if let screen = NSScreen.main {
            let size = NSSize(width: min(Self.viewport.width, screen.visibleFrame.width - 80),
                              height: min(Self.viewport.height + Self.barHeight, screen.visibleFrame.height - 80))
            window.setFrame(window.frameRect(forContentRect: NSRect(origin: .zero, size: size)), display: false)
            window.center()
        }
        isShown = true
        bar.update(url: webView.url, canGoBack: webView.canGoBack, canGoForward: webView.canGoForward)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Puts it back off screen, where it keeps working: transparent, beyond the screens, never in front.
    public func hide() {
        isShown = false
        window.offScreen = true
        window.styleMask = [.borderless]
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.level = .init(rawValue: NSWindow.Level.normal.rawValue - 1)
        window.setFrame(NSRect(x: -30_000, y: -30_000, width: Self.viewport.width, height: Self.viewport.height + Self.barHeight), display: false)
        window.orderFrontRegardless()
    }

    // MARK: Pages

    /// Opens a page and waits for it to load (up to `timeout`).
    public func open(_ url: URL, timeout: TimeInterval = 25) async throws -> (url: String, title: String) {
        load(url)
        try await settle(started: true, timeout: timeout)
        return (webView.url?.absoluteString ?? url.absoluteString, webView.title ?? "")
    }

    /// Loads HTML as a page (tests, and pages Hench makes).
    public func load(html: String, baseURL: URL? = nil) async throws {
        navigations += 1
        webView.loadHTMLString(html, baseURL: baseURL)
        try await settle(started: true, timeout: 15)
    }

    private func load(_ url: URL) {
        navigations += 1
        lastError = nil
        webView.load(URLRequest(url: url))
    }

    public func back() async throws -> Bool {
        guard webView.canGoBack else { return false }
        navigations += 1
        webView.goBack()
        try await settle(started: true)
        return true
    }

    public func forward() async throws -> Bool {
        guard webView.canGoForward else { return false }
        navigations += 1
        webView.goForward()
        try await settle(started: true)
        return true
    }

    public var url: String { webView.url?.absoluteString ?? "" }
    public var title: String { webView.title ?? "" }
    public var host: String { webView.url?.host ?? "" }

    /// The page as compact text with refs, from line `from`, about `limit` characters.
    public func read(from: Int = 0, limit: Int = 8000) async throws -> Page {
        let result = try await run("return __hench.read(from, limit)", ["from": from, "limit": limit])
        guard let object = result as? [String: Any] else { throw HostError(.commandFailed, "Hench's browser could not read the page") }
        let scroll = object["scroll"] as? [String: Any]
        return Page(text: object["text"] as? String ?? "", next: (object["next"] as? NSNumber)?.intValue, title: object["title"] as? String ?? "",
                    url: object["url"] as? String ?? url, scrollY: (scroll?["y"] as? NSNumber)?.intValue ?? 0,
                    viewport: (scroll?["viewport"] as? NSNumber)?.intValue ?? 0, height: (scroll?["height"] as? NSNumber)?.intValue ?? 0,
                    signIn: object["sign_in"] as? String)
    }

    /// What a ref is, before acting on it.
    public func inspect(_ ref: String) async throws -> Control {
        let object = try await call("return __hench.inspect(ref)", ["ref": ref])
        return Control(role: object["role"] as? String ?? "", name: object["name"] as? String ?? "", secret: object["secret"] as? Bool ?? false,
                       submits: object["submits"] as? Bool ?? false, form: object["form"] as? String ?? "",
                       submitLabel: object["submit_label"] as? String ?? "", disabled: object["disabled"] as? Bool ?? false,
                       isSelect: object["select"] as? Bool ?? false, isTextField: object["text_field"] as? Bool ?? false)
    }

    /// Clicks a ref as a person would (pointer and mouse events, then a click), and waits for what it started.
    public func click(_ ref: String) async throws {
        let before = navigations
        _ = try await call("return __hench.click(ref)", ["ref": ref])
        try await settle(started: navigations != before)
    }

    /// Types into a ref (replacing what's there unless `clear` is false), the way a person's typing reaches the page;
    /// `submit` then presses Return.
    public func type(_ ref: String, text: String, clear: Bool = true, submit: Bool = false) async throws {
        let before = navigations
        _ = try await call("return __hench.type(ref, text, clear, submit)", ["ref": ref, "text": text, "clear": clear, "submit": submit])
        try await settle(started: navigations != before)
    }

    /// Chooses options of a list by their label or value. Returns the labels chosen.
    public func select(_ ref: String, _ options: [String]) async throws -> [String] {
        let object = try await call("return __hench.select(ref, options)", ["ref": ref, "options": options])
        try await settle(started: false)
        return object["chosen"] as? [String] ?? []
    }

    /// Scrolls the page by screens (down or up), or a ref into view. Returns where the page is.
    public func scroll(ref: String? = nil, up: Bool = false, pages: Double = 1) async throws -> (y: Int, height: Int, viewport: Int) {
        let object = try await call("return __hench.scroll(ref, direction, pages)", ["ref": ref ?? NSNull(), "direction": up ? "up" : "down", "pages": pages])
        try await settle(started: false)
        return ((object["y"] as? NSNumber)?.intValue ?? 0, (object["height"] as? NSNumber)?.intValue ?? 0, (object["viewport"] as? NSNumber)?.intValue ?? 0)
    }

    /// A picture of what the page shows, at most `maxSide` points on its longer side.
    public func snapshot(maxSide: CGFloat = 1280) async throws -> NSImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.snapshotWidth = NSNumber(value: Double(min(webView.bounds.width, maxSide)))
        configuration.afterScreenUpdates = true
        return try await webView.takeSnapshot(configuration: configuration)
    }

    /// The page as a JPEG for the live view, at most `maxSide` pixels on its long side.
    public func picture(maxSide: Int, quality: Double) async -> (jpeg: Data, width: Int, height: Int, title: String)? {
        guard let image = try? await snapshot(maxSide: CGFloat(maxSide)),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else { return nil }
        return (jpeg, cgImage.width, cgImage.height, title)
    }

    /// What the page asked in alerts and confirms since the last call, answered already.
    public func takeDialogs() -> [String] {
        defer { dialogs = [] }
        return dialogs
    }

    // MARK: Signing in, from the person's iPhone

    /// The sign-in form on the current page, if there is one: the refs of its username/email field, password field and
    /// one-time-code field (any may be nil), and the page's host (e.g. "github.com").
    public func signInFields() async -> (host: String, username: String?, password: String?, code: String?)? {
        guard let object = try? await run("return __hench.signInFields()", [:]) as? [String: Any] else { return nil }
        return (object["host"] as? String ?? host, object["username"] as? String, object["password"] as? String, object["code"] as? String)
    }

    /// Types the given values into those fields and submits the form (presses its submit button, or Return in the last field
    /// filled). The values never appear in logs, events, tool results, traces, ledgers or what Claude reads: they go
    /// to the page as arguments, never as script text, and the fields they fill read as "(filled)" from then on.
    /// Returns the page's host and title after it settles, so the caller can tell Claude "Signed in" without any secret.
    public func fillSignIn(username: String?, password: String?, code: String?) async throws -> (host: String, title: String) {
        guard let fields = await signInFields() else { throw HostError(.notFound, "There's no sign-in form on the page in Hench's browser.") }
        let refs: [String: Any] = ["username": fields.username ?? NSNull(), "password": fields.password ?? NSNull(), "code": fields.code ?? NSNull()]
        let values: [String: Any] = ["username": username ?? NSNull(), "password": password ?? NSNull(), "code": code ?? NSNull()]
        let before = navigations
        let result: [String: Any]?
        do {
            result = try await run("return __hench.fillSignIn(fields, values)", ["fields": refs, "values": values]) as? [String: Any]
        } catch {
            // Not even WebKit's message: the page's own error text could repeat what was typed.
            throw HostError(.commandFailed, "The sign-in form on \(host) didn't take the details")
        }
        if let message = result?["error"] as? String { throw HostError(.notFound, message) }
        try await settle(started: navigations != before, timeout: 25)
        return (host, title)
    }

    // MARK: Running the page script

    /// Calls the page script and fails as a host error when it says so (a stale ref, not a field).
    private func call(_ body: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        guard let object = try await run(body, arguments) as? [String: Any] else {
            throw HostError(.commandFailed, "Hench's browser could not reach the page")
        }
        if let error = object["error"] as? String {
            let message = object["message"] as? String ?? error
            throw HostError(error == "stale" ? .staleState : .invalidArguments, message)
        }
        return object
    }

    private func run(_ body: String, _ arguments: [String: Any]) async throws -> Any? {
        do {
            return try await webView.callAsyncJavaScript(PageScript.call(body), arguments: arguments, in: nil, contentWorld: Self.world)
        } catch {
            // The script's own text and arguments are never repeated: a sign-in's values are among them.
            throw HostError(.commandFailed, "The page in Hench's browser didn't answer (\((error as NSError).localizedDescription.prefix(120)))")
        }
    }

    // MARK: Waiting for pages

    /// Waits for a load the action started (or one that starts within a moment of it), then a moment more for the
    /// page's scripts.
    private func settle(started: Bool, timeout: TimeInterval = 20) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        if !started {
            // A click may start a navigation a little later (scripts, form submission).
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        while webView.isLoading, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        if webView.isLoading, Date() >= deadline {
            throw HostError(.timeout, "\(host.isEmpty ? "The page" : host) is still loading after \(Int(timeout)) seconds")
        }
        if let lastError {
            self.lastError = nil
            throw HostError(.commandFailed, lastError)
        }
    }
}

// MARK: - Delegates

extension HenchBrowser: WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigations += 1
        bar.update(url: webView.url, canGoBack: webView.canGoBack, canGoForward: webView.canGoForward)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        bar.update(url: webView.url, canGoBack: webView.canGoBack, canGoForward: webView.canGoForward)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        guard error.code != NSURLErrorCancelled else { return }
        lastError = "The page didn't open: \(error.localizedDescription)"
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        guard error.code != NSURLErrorCancelled else { return }
        lastError = "The page didn't finish loading: \(error.localizedDescription)"
    }

    /// One page at a time: a link to a new window opens here.
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                        windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        dialogs.append("The page said: \(message.prefix(300))")
    }

    /// Nobody is there to answer: Cancel, and Claude hears what was asked.
    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        if isShown, let window = webView.window {
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
        }
        dialogs.append("The page asked “\(message.prefix(300))”, and Hench answered Cancel.")
        return false
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                        initiatedByFrame frame: WKFrameInfo) async -> String? {
        dialogs.append("The page asked for text (“\(prompt.prefix(200))”), and Hench answered Cancel.")
        return nil
    }

    /// Closing the window puts the browser back off screen, still signed in.
    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }
}

/// The browser's window: off screen while Hench works in it, so it may sit beyond every screen.
final class BrowserWindow: NSWindow {
    var offScreen = true
    override var canBecomeKey: Bool { !offScreen }
    override var canBecomeMain: Bool { !offScreen }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        offScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// Back, forward and the address, for the person signing in.
@MainActor
final class BrowserBar: NSView, NSTextFieldDelegate {
    weak var browser: HenchBrowser?
    private let backButton = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")!, target: nil, action: nil)
    private let forwardButton = NSButton(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward")!, target: nil, action: nil)
    private let address = NSTextField()

    override init(frame: NSRect) {
        super.init(frame: frame)
        for button in [backButton, forwardButton] {
            button.bezelStyle = .texturedRounded
            button.target = self
        }
        backButton.action = #selector(goBack)
        forwardButton.action = #selector(goForward)
        address.placeholderString = "Website to sign in to"
        address.lineBreakMode = .byTruncatingTail
        address.target = self
        address.action = #selector(go)
        let stack = NSStackView(views: [backButton, forwardButton, address])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        stack.frame = bounds
        stack.autoresizingMask = [.width, .height]
        addSubview(stack)
    }

    required init?(coder: NSCoder) { nil }

    func update(url: URL?, canGoBack: Bool, canGoForward: Bool) {
        if address.currentEditor() == nil { address.stringValue = url?.absoluteString ?? "" }
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
    }

    @objc private func goBack() { browser?.webView.goBack() }
    @objc private func goForward() { browser?.webView.goForward() }

    @objc private func go() {
        var text = address.stringValue.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.scheme == "https" || url.scheme == "http" else { return }
        browser?.webView.load(URLRequest(url: url))
    }
}
