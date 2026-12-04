import AppKit
import Foundation
import HostEngine
import HostKit
import WebKit
import XCTest
@testable import HenchBrowser

/// Hench's browser against local pages: how it reads them (refs, values, no passwords), acting on refs, the picture,
/// asking first before a form sends, buys, books or deletes, and filling a sign-in without the values ever showing.
@MainActor
final class HenchBrowserTests: XCTestCase {
    private var made: HenchBrowser?
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-browser-\(UUID().uuidString)")

    /// One browser per test, keeping nothing.
    private var browser: HenchBrowser! {
        if let made { return made }
        _ = NSApplication.shared
        let browser = HenchBrowser(persistent: false)
        made = browser
        return browser
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// A value from the page's own world, as the page's scripts see it.
    private func page(_ script: String) async throws -> Any? {
        try await browser.webView.evaluateJavaScript(script)
    }

    private func ref(_ text: String, _ needle: String) throws -> String {
        let line = try XCTUnwrap(text.split(separator: "\n").first { $0.contains(needle) }, "no line with \(needle) in:\n\(text)")
        return String(line.dropFirst().prefix { $0 != "]" })
    }

    static let shop = """
    <!doctype html><html><head><title>Checkout</title>
    <style>.gone { display: none }</style></head><body>
    <h1>Your basket</h1>
    <p>Two tickets to <b>Lisbon</b>, 14 March.</p>
    <a href="/help">Help with this order</a>
    <p class="gone">Hidden promo code SECRET-PROMO</p>
    <div aria-hidden="true">Not for readers</div>
    <button id="more" onclick="this.dataset.n = (+this.dataset.n || 0) + 1; document.getElementById('count').textContent = 'Clicked ' + this.dataset.n">Add a ticket</button>
    <span id="count">Clicked 0</span>
    <form id="pay" action="/checkout" onsubmit="event.preventDefault(); document.body.dataset.ordered = 'yes'">
      <label>Email <input id="email" type="email" value="sam@example.com"></label>
      <label>Password <input id="pw" type="password" value="hunter2-very-secret"></label>
      <label>Card <input id="card" autocomplete="cc-number" value="4242424242424242"></label>
      <label>Seat <select id="seat"><option>Window</option><option selected>Aisle</option><option value="mid">Middle</option></select></label>
      <label><input id="news" type="checkbox"> Send me offers</label>
      <button type="button" id="next">Next</button>
      <button type="submit">Place order</button>
    </form>
    <form id="find" action="/search" onsubmit="event.preventDefault(); document.body.dataset.searched = document.getElementById('q').value">
      <input id="q" type="search" placeholder="Search flights">
    </form>
    <div style="height: 3000px"></div><p>The end of the page</p>
    </body></html>
    """

    func testItReadsThePageAsTextWithRefsAndNeverReadsPasswords() async throws {
        try await browser.load(html: Self.shop, baseURL: URL(string: "https://shop.example.com/basket"))
        let page = try await browser.read()
        let text = page.text
        XCTAssertEqual(page.title, "Checkout")
        XCTAssertEqual(page.url, "https://shop.example.com/basket")
        XCTAssertTrue(text.contains("# Your basket"), text)
        XCTAssertTrue(text.contains("Two tickets to Lisbon, 14 March."), text)
        XCTAssertTrue(text.contains(#"link "Help with this order" → /help"#), text)
        XCTAssertTrue(text.contains(#"button "Add a ticket""#), text)
        XCTAssertTrue(text.contains(#"textbox "Email" = "sam@example.com""#), text)
        XCTAssertTrue(text.contains(#"password "Password" (filled)"#), text)
        XCTAssertTrue(text.contains(#"textbox "Card" (filled)"#), text)
        XCTAssertTrue(text.contains(#"combobox "Seat" = "Aisle" options: Window | Aisle | Middle"#), text)
        XCTAssertTrue(text.contains(#"checkbox "Send me offers" (not checked)"#), text)
        XCTAssertTrue(text.contains(#"button "Place order" (submits the form)"#), text)
        XCTAssertTrue(text.contains(#"searchbox "Search flights""#), text)
        XCTAssertEqual(page.signIn, "shop.example.com", "a password field: the page asks to sign in")
        for secret in ["hunter2-very-secret", "4242424242424242", "SECRET-PROMO", "Not for readers"] {
            XCTAssertFalse(text.contains(secret), "\(secret) was read")
        }
        // Every ref is unique and stays the same on the next read.
        let refs = text.split(separator: "\n").filter { $0.hasPrefix("[") }.map { String($0.prefix { $0 != " " }) }
        XCTAssertEqual(Set(refs).count, refs.count)
        let again = try await browser.read()
        XCTAssertEqual(try ref(again.text, "Place order"), try ref(text, "Place order"))

        // A long page comes in parts.
        let first = try await browser.read(limit: 200)
        let next = try XCTUnwrap(first.next)
        let rest = try await browser.read(from: next, limit: 8000)
        XCTAssertFalse(first.text.contains("The end of the page"))
        XCTAssertTrue(rest.text.contains("The end of the page"), rest.text)
    }

    func testItActsOnRefsAndTakesAPicture() async throws {
        try await browser.load(html: Self.shop, baseURL: URL(string: "https://shop.example.com/basket"))
        let text = try await browser.read().text
        try await browser.click(try ref(text, "Add a ticket"))
        try await browser.click(try ref(text, "Add a ticket"))
        let after = try await browser.read().text
        XCTAssertTrue(after.contains("Clicked 2"), after)

        try await browser.type(try ref(text, "\"Email\""), text: "lee@example.com")
        let email = try await page("document.getElementById('email').value") as? String
        XCTAssertEqual(email, "lee@example.com")
        try await browser.type(try ref(text, "Search flights"), text: "LIS", submit: true)
        let searched = try await page("document.body.dataset.searched") as? String
        XCTAssertEqual(searched, "LIS", "Return submits the form")

        let chosen = try await browser.select(try ref(text, "\"Seat\""), ["middle"])
        XCTAssertEqual(chosen, ["Middle"])
        let seat = try await page("document.getElementById('seat').value") as? String
        XCTAssertEqual(seat, "mid")
        try await browser.click(try ref(text, "Send me offers"))
        let checked = try await page("document.getElementById('news').checked") as? Bool
        XCTAssertEqual(checked, true)

        let moved = try await browser.scroll(pages: 1)
        XCTAssertGreaterThan(moved.y, 0)

        // Refs from a page that has gone fail clearly.
        try await browser.load(html: "<p>Another page</p>")
        do {
            try await browser.click(try ref(text, "Add a ticket"))
            XCTFail("a ref from the last page")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .staleState)
            XCTAssertTrue(error.message.contains("Read it again"), error.message)
        }

        try await browser.load(html: "<body style='margin:0;background:#ff0000'><h1>Red</h1></body>")
        let image = try await browser.snapshot(maxSide: 640)
        XCTAssertEqual(image.size.width, 640, accuracy: 1)
        XCTAssertGreaterThan(image.size.height, 300)
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let corner = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide - 5, y: bitmap.pixelsHigh - 5)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(corner.redComponent, 0.8, "the picture shows the page")
        XCTAssertLessThan(corner.greenComponent, 0.3)
    }

    func testAPageKeepsRunningWithNobodyLooking() async throws {
        try await browser.load(html: "<script>window.ticks = 0; setInterval(() => window.ticks++, 20)</script>")
        try await Task.sleep(nanoseconds: 600_000_000)
        let ticks = try await page("window.ticks") as? Int ?? 0
        XCTAssertGreaterThan(ticks, 10, "timers aren't throttled while it's off screen")
        let state = try await page("[document.visibilityState, document.hidden]") as? [Any]
        XCTAssertEqual(state?.first as? String, "visible", "pages see themselves shown, so they render and load as usual")
        XCTAssertEqual(state?.last as? Bool, false)
        let frames = try await browser.webView.callAsyncJavaScript("""
        return await Promise.race([
          new Promise((done) => { let n = 0; const tick = () => (++n < 5 ? requestAnimationFrame(tick) : done(n)); requestAnimationFrame(tick); }),
          new Promise((done) => setTimeout(() => done(-1), 2000)),
        ]);
        """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(frames as? Int, 5, "animation frames come, so pages that draw with them work")
    }

    // MARK: Operations and approvals

    private func operations() -> (OperationRegistry, ActionHost) {
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false,
                                             startKillSwitch: false, persistTasks: false))
        let browser = self.browser!
        BrowserOperations.register(host.operations) { browser }
        return (host.operations, host)
    }

    private func call(_ host: ActionHost, _ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        let operation = try XCTUnwrap(host.operations.operation(named: name))
        let context = host.context(caller: Caller(.local, name: "test"), session: "s", asksForRisks: true, approvalTimeout: 10)
        return try await operation.handler(Arguments(args), context).structured
    }

    /// Waits for the approval the call asks for, and answers it.
    private func answer(_ host: ActionHost, approve: Bool) async throws -> ApprovalRequest {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let request = await host.approvals.pending().first {
                if approve { try await host.approvals.approve(id: request.id, actionHash: request.actionHash) } else { try await host.approvals.deny(id: request.id) }
                return request
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw HostError(.timeout, "no approval was asked for")
    }

    func testSubmittingAnOrderAsksThePersonFirst() async throws {
        let (_, host) = operations()
        try await browser.load(html: Self.shop, baseURL: URL(string: "https://shop.example.com/basket"))
        let read = try await call(host, BrowserOperations.read, [:])
        let text = try XCTUnwrap(read["page"]?.stringValue)
        XCTAssertNotNil(read["sign_in"]?.stringValue, "Claude hears the page asks to sign in")

        // A button that doesn't submit, and a search, go ahead without asking.
        _ = try await call(host, BrowserOperations.click, ["ref": .string(try ref(text, "\"Next\""))])
        _ = try await call(host, BrowserOperations.type, ["ref": .string(try ref(text, "Search flights")), "text": "LIS", "submit": true])
        let asked = await host.approvals.pending()
        XCTAssertTrue(asked.isEmpty)

        // Placing the order asks first; declined, nothing is ordered.
        let order: [String: JSONValue] = ["ref": .string(try ref(text, "Place order"))]
        async let declined: JSONValue = call(host, BrowserOperations.click, order)
        let request = try await answer(host, approve: false)
        XCTAssertEqual(request.risks, [.purchase])
        XCTAssertEqual(request.op, BrowserOperations.click)
        XCTAssertTrue(request.summary.contains("Place order"), request.summary)
        do {
            _ = try await declined
            XCTFail("ordered without approval")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .policyDenied)
        }
        var ordered = try await page("document.body.dataset.ordered") as? String
        XCTAssertNil(ordered)

        // Approved, it goes through.
        async let approved: JSONValue = call(host, BrowserOperations.click, order)
        _ = try await answer(host, approve: true)
        _ = try await approved
        ordered = try await page("document.body.dataset.ordered") as? String
        XCTAssertEqual(ordered, "yes")

        // Hench never types a password.
        do {
            _ = try await call(host, BrowserOperations.type, ["ref": .string(try ref(text, "\"Password\"")), "text": "guess"])
            XCTFail("typed a password")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .policyDenied)
        }
        let password = try await page("document.getElementById('pw').value") as? String
        XCTAssertEqual(password, "hunter2-very-secret")
    }

    func testRisksOfSubmittingAFormComeFromItsButtonAndWhereItGoes() {
        func control(_ name: String, form: String = "", submit: String = "", submits: Bool = true) -> HenchBrowser.Control {
            HenchBrowser.Control(role: "button", name: name, secret: false, submits: submits, form: form, submitLabel: submit, disabled: false,
                                isSelect: false, isTextField: false)
        }
        XCTAssertEqual(BrowserOperations.risks(control("Book now"), submitting: true), [.purchase])
        XCTAssertEqual(BrowserOperations.risks(control("Reserve a table"), submitting: true), [.purchase])
        XCTAssertEqual(BrowserOperations.risks(control("Continue", form: "/cart/checkout"), submitting: true), [.purchase])
        XCTAssertEqual(BrowserOperations.risks(control("Go", form: "message /messages/send"), submitting: true), [.send])
        XCTAssertEqual(BrowserOperations.risks(control("Yes", form: "delete-account"), submitting: true), [.delete])
        XCTAssertEqual(BrowserOperations.risks(control("Search", form: "/search"), submitting: true), [])
        XCTAssertEqual(BrowserOperations.risks(control("Facebook"), submitting: false), [], "whole words only")
        XCTAssertEqual(BrowserOperations.risks(control("Next", form: "/checkout", submits: false), submitting: false), [],
                       "a button that doesn't submit carries only its own label")
    }

    // MARK: Signing in from the iPhone

    static let signIn = """
    <!doctype html><html><head><title>Sign in</title></head><body>
    <form id="f" action="/session">
      <input id="user" name="login" type="text">
      <input id="pw" type="password">
      <input id="otp" name="otp" inputmode="numeric" maxlength="6">
      <input id="go" type="submit" value="Sign in">
    </form>
    <script>
      window.seen = { input: 0 };
      for (const id of ['user', 'pw', 'otp']) document.getElementById(id).addEventListener('input', () => window.seen.input++);
      document.getElementById('f').addEventListener('submit', (event) => {
        event.preventDefault();
        window.seen.submitted = true;
        document.title = 'Welcome';
      });
    </script>
    </body></html>
    """

    func testSignInFieldsAreFoundFilledAndNeverRead() async throws {
        let (_, host) = operations()
        try await browser.load(html: Self.signIn, baseURL: URL(string: "https://accounts.example.com/login"))
        let found = await browser.signInFields()
        let fields = try XCTUnwrap(found)
        XCTAssertEqual(fields.host, "accounts.example.com")
        let refs = try await call(host, BrowserOperations.read, [:])["page"]?.stringValue ?? ""
        XCTAssertEqual(fields.username, try ref(refs, "textbox \"login\""), "the text field just before the password")
        XCTAssertEqual(fields.password, try ref(refs, "password"))
        XCTAssertEqual(fields.code, try ref(refs, "\"otp\""))

        let username = "sam.lee@example.com", password = "correct horse battery staple", code = "731905"
        let signedIn = try await browser.fillSignIn(username: username, password: password, code: code)
        XCTAssertEqual(signedIn.host, "accounts.example.com")
        XCTAssertEqual(signedIn.title, "Welcome", "the form was submitted")
        let values = try await page("[user.value, pw.value, otp.value, window.seen.input, window.seen.submitted]") as? [Any]
        XCTAssertEqual(values?[0] as? String, username)
        XCTAssertEqual(values?[1] as? String, password)
        XCTAssertEqual(values?[2] as? String, code)
        XCTAssertEqual(values?[3] as? Int, 3, "the page saw each field typed in, as a framework would")
        XCTAssertEqual(values?[4] as? Bool, true)

        // Nothing Claude can read says what was filled in.
        var everything = ""
        for name in [BrowserOperations.read, BrowserOperations.snapshot] {
            everything += try await call(host, name, [:]).jsonString()
        }
        let user = try ref(refs, "textbox \"login\"")
        let inspected = try await browser.inspect(user)
        XCTAssertTrue(inspected.secret, "filled by a sign-in: never read again")
        everything += String(describing: inspected)
        for secret in [username, password, code] {
            XCTAssertFalse(everything.contains(secret), "\(secret) leaked")
        }
        XCTAssertTrue(everything.contains("(filled)"))
    }

    func testAUsernameMarkedByAutocompleteWinsAndNoFormMeansNoFields() async throws {
        try await browser.load(html: """
        <form><input id="email" autocomplete="email"><input id="other" type="text"><input type="password"><button>Log in</button></form>
        """, baseURL: URL(string: "https://example.org/"))
        let found = await browser.signInFields()
        let fields = try XCTUnwrap(found)
        let text = try await browser.read().text
        XCTAssertEqual(fields.username, try ref(text, "textbox \"email\""))
        XCTAssertNil(fields.code)
        try await browser.load(html: "<p>No sign-in here</p><input type=search>")
        let none = await browser.signInFields()
        XCTAssertNil(none)
        do {
            _ = try await browser.fillSignIn(username: "a", password: "b", code: nil)
            XCTFail("filled a page with no sign-in")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .notFound)
        }
    }
}
