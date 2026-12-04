import Foundation
import HostKit

/// A field of a sign-in form, as the phone shows it: `username` (or email), `password`, or `code` (a one-time code).
public enum SignInField: String, Codable, Hashable, Sendable, CaseIterable {
    case username, password, code
}

/// Where a sign-in request stands.
public enum SignInStatus: String, Codable, Hashable, Sendable {
    /// Waiting for the person, on their iPhone.
    case pending
    /// What they sent is being typed into the page.
    case signingIn = "signing_in"
    case signedIn = "signed_in"
    /// The page took what they sent and asks for something more (a code, or the password on its own page).
    case sent
    /// It didn't work, and the tries are used up.
    case failed
    case cancelled
    case expired

    public var isFinal: Bool { ![.pending, .signingIn].contains(self) }
}

/// One request to sign in, as the phone and the Mac's window see it. It never holds what the person sends.
public struct SignInRequest: Hashable, Sendable {
    public let id: String
    /// The site's host, e.g. "github.com".
    public let site: String
    /// Why, in Hench's words.
    public let reason: String
    public let fields: [SignInField]
    public var status: SignInStatus
    /// The answer awaited: an answer names it, and each one moves it on, so no answer is taken twice.
    public var attempt: Int
    /// After a try that didn't work, while another may be made: in words.
    public var note: String?
    public let expiresAt: Int64

    /// "Sign in to github.com", or "Enter the code for github.com" when only a code is asked for.
    public var title: String {
        fields == [.code] ? "Enter the code for \(site)" : "Sign in to \(site)"
    }
}

/// What the person sends from their iPhone: kept only while it is typed into the page. It describes itself as redacted,
/// so it never ends up in a log line or a dump by accident.
public struct SignInValues: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var username: String?
    public var password: String?
    public var code: String?

    public init(username: String? = nil, password: String? = nil, code: String? = nil) {
        self.username = username; self.password = password; self.code = code
    }

    public var description: String { "SignInValues(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// How a sign-in ended, as the planner hears it: whether they are signed in, and a sentence. Never a value.
public struct SignInResult: Hashable, Sendable {
    public var signedIn: Bool
    public var site: String
    public var message: String

    public var structured: JSONValue {
        ["signed_in": .bool(signedIn), "site": .string(site), "message": .string(message)]
    }
}

/// Signing in to sites from the iPhone (docs/hench-link.md, "Signing in from the iPhone"): the planner asks
/// (`request_sign_in`), the phone shows a card with the form's fields, the person fills it with Apple Passwords, and
/// what they send is typed into the browser's page here and forgotten. The planner hears only how it went.
///
/// One request at a time. It waits up to `lifetime` (five minutes) for the person; an answer must name the request and
/// the attempt it answers, so an old or repeated answer is refused. A try that didn't work (the page asks for the same
/// again) lets them try again, up to `tries` times. The coordinator shows each change (`present`); without one showing
/// it (no conversation running), nothing is asked.
public actor SignInRelay {
    public static let defaultLifetime: TimeInterval = 5 * 60
    public static let defaultTries = 3
    /// The longest value taken from the phone.
    static let longestValue = 1024

    /// Whether signing in is offered at all: only with a browser to fill.
    public nonisolated let offered: Bool
    private let filling: SignInFilling?
    private let lifetime: TimeInterval
    private let settle: TimeInterval
    private let tries: Int
    private let now: @Sendable () -> Date
    private var presenter: (@Sendable (SignInRequest) async -> Bool)?
    private var current: Waiting?

    struct Waiting {
        var request: SignInRequest
        /// The form as it was when the planner asked, to tell a try that didn't work from a next step.
        var form: (host: String, fields: [SignInField])
        var continuation: CheckedContinuation<Result<SignInResult, HostError>, Never>
        var timer: Task<Void, Never>?
    }

    /// `settle`: how long the page is given after a fill before it is read again.
    public init(filling: SignInFilling?, lifetime: TimeInterval = SignInRelay.defaultLifetime, settle: TimeInterval = 1.5,
                tries: Int = SignInRelay.defaultTries, now: @escaping @Sendable () -> Date = { Date() }) {
        self.filling = filling
        offered = filling != nil
        self.lifetime = lifetime
        self.settle = settle
        self.tries = max(1, tries)
        self.now = now
    }

    /// Who shows requests to the person (the coordinator): told of every change; for a new request it answers whether
    /// it could show it.
    public func present(with presenter: @escaping @Sendable (SignInRequest) async -> Bool) {
        self.presenter = presenter
    }

    /// The request waiting now, if any.
    public var waiting: SignInRequest? { current?.request }

    // MARK: The planner asks

    /// Asks the person to sign in to the site on the browser's page, and waits for how it ends.
    public func request(reason: String) async throws -> SignInResult {
        guard let filling else {
            throw HostError("unavailable", "Signing in from their iPhone isn't set up on this computer.")
        }
        guard current == nil else {
            throw HostError(.invalidArguments, "Hench is already waiting for them to sign in. Wait for that to end first.")
        }
        let found = await filling.signInFields()
        let fields = found.map { form in SignInField.allCases.filter { field in
            switch field {
            case .username: form.username
            case .password: form.password
            case .code: form.code
            }
        } } ?? []
        guard let found, !fields.isEmpty, let site = Self.site(found.host) else {
            throw HostError(.notFound, """
                There's no sign-in form with a username, password or code on the browser's page. If the site only offers a \
                passkey, it can't be done from their iPhone: tell them so.
                """)
        }
        guard current == nil else {
            throw HostError(.invalidArguments, "Hench is already waiting for them to sign in. Wait for that to end first.")
        }
        let request = SignInRequest(id: UUID().uuidString.lowercased(), site: site, reason: Self.reason(reason), fields: fields,
                                    status: .pending, attempt: 1, note: nil,
                                    expiresAt: Int64(now().addingTimeInterval(lifetime).timeIntervalSince1970 * 1000))
        let id = request.id
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                current = Waiting(request: request, form: (found.host, fields), continuation: continuation)
                current?.timer = Task { [weak self, lifetime] in
                    try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    await self?.expire(id)
                }
                Task { await self.show(id) }
            }
        } onCancel: {
            Task { await self.stop(id) }
        }
        return try outcome.get()
    }

    private func show(_ id: String) async {
        guard let request = current?.request, request.id == id else { return }
        let shown = await presenter?(request) ?? false
        guard !shown, let waiting = current, waiting.request.id == id else { return }
        current = nil
        waiting.timer?.cancel()
        waiting.continuation.resume(returning: .failure(HostError(
            "unavailable", "Signing in from their iPhone works only while you're answering a message from them.")))
    }

    // MARK: The person answers

    /// What the person sent from their iPhone for request `id`, answering `attempt`. Throws `not_found` when no such
    /// request waits for that answer (it ended, expired, or the answer is old or repeated), and `invalid_request` when a
    /// field it asks for is missing. The values are typed into the page right after, and then forgotten.
    public func answer(_ id: String, attempt: Int, values: SignInValues) throws {
        guard var waiting = current, waiting.request.id == id else { throw LinkError.notFound("This sign-in is over.") }
        guard waiting.request.status == .pending, attempt == waiting.request.attempt else {
            throw LinkError.notFound("This was already sent.")
        }
        guard Int64(now().timeIntervalSince1970 * 1000) < waiting.request.expiresAt else {
            Task { await self.expire(id) }
            throw LinkError.notFound("This sign-in expired.")
        }
        var given = SignInValues()
        for field in waiting.request.fields {
            switch field {
            case .username:
                given.username = values.username?.trimmingCharacters(in: .whitespacesAndNewlines)
            case .password:
                given.password = values.password
            case .code:
                given.code = values.code?.filter { !$0.isWhitespace && $0 != "-" }
            }
        }
        let missing = waiting.request.fields.filter { field in
            let value = field == .username ? given.username : field == .password ? given.password : given.code
            return (value ?? "").isEmpty
        }
        guard missing.isEmpty else {
            throw LinkError.invalid("Fill in \(missing.map(Self.name).joined(separator: " and ")) first.")
        }
        guard [given.username, given.password, given.code].allSatisfy({ ($0?.count ?? 0) <= Self.longestValue }) else {
            throw LinkError.invalid("That's too long.")
        }
        waiting.request.status = .signingIn
        waiting.request.attempt += 1
        waiting.request.note = nil
        current = waiting
        let request = waiting.request
        Task {
            _ = await self.presenter?(request)
            await self.fill(id, given)
        }
    }

    /// The person cancelled on their iPhone.
    public func cancel(_ id: String) async throws {
        guard let waiting = current, waiting.request.id == id, waiting.request.status == .pending else {
            throw LinkError.notFound("This sign-in is over.")
        }
        await finish(.cancelled, result: SignInResult(signedIn: false, site: waiting.request.site,
                                                      message: "They didn't sign in to \(waiting.request.site): they cancelled."))
    }

    /// The work it was for stopped (the person pressed Stop, or the task ended): whatever waits ends, cancelled.
    public func stopAll() async {
        guard let waiting = current else { return }
        await stop(waiting.request.id)
    }

    private func stop(_ id: String) async {
        guard let waiting = current, waiting.request.id == id else { return }
        await finish(.cancelled, result: SignInResult(signedIn: false, site: waiting.request.site,
                                                      message: "They didn't sign in to \(waiting.request.site): it was stopped."))
    }

    private func expire(_ id: String) async {
        guard let waiting = current, waiting.request.id == id, waiting.request.status == .pending else { return }
        await finish(.expired, result: Self.expired(waiting.request.site))
    }

    // MARK: Filling

    /// Types what they sent into the page, then reads the page again: no sign-in form means they're in; the same form
    /// again means it didn't work; another form (a code, a password on its own page) is the next step.
    private func fill(_ id: String, _ values: SignInValues) async {
        let filled = await put(values)
        if settle > 0 { try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000)) }
        let after = await filling?.signInFields()
        guard var waiting = current, waiting.request.id == id, waiting.request.status == .signingIn else { return }
        let site = waiting.request.site
        let fields = after.map { form in SignInField.allCases.filter { field in
            switch field {
            case .username: form.username
            case .password: form.password
            case .code: form.code
            }
        } } ?? []
        if filled, fields.isEmpty {
            await finish(.signedIn, result: SignInResult(signedIn: true, site: site, message: "Signed in to \(site)."))
            return
        }
        let sameForm = (after.map { Self.site($0.host) == Self.site(waiting.form.host) } ?? false) && fields == waiting.form.fields
        if filled, !fields.isEmpty, !sameForm, let after {
            await finish(.sent, result: SignInResult(signedIn: false, site: site, message: Self.next(site: site, host: after.host, fields: fields)))
            return
        }
        // It didn't work: the same form is back, or it couldn't be filled.
        let used = waiting.request.attempt - 1
        if Int64(now().timeIntervalSince1970 * 1000) >= waiting.request.expiresAt {
            await finish(.expired, result: Self.expired(site))
        } else if used >= tries {
            waiting.request.note = "Didn't work"
            current = waiting
            await finish(.failed, result: SignInResult(signedIn: false, site: site, message: """
                Signing in to \(site) didn't work after \(used) tries. Tell them; don't ask again unless they want to.
                """))
        } else {
            waiting.request.status = .pending
            waiting.request.note = "Didn't work, try again"
            current = waiting
            _ = await presenter?(waiting.request)
        }
    }

    /// Hands the values to the browser; they go out of scope when it returns. True when the form was filled and sent.
    private func put(_ values: SignInValues) async -> Bool {
        guard let filling else { return false }
        do {
            _ = try await filling.fillSignIn(username: values.username, password: values.password, code: values.code)
            return true
        } catch {
            // The browser's error is not passed on: it is no one's business what was typed.
            return false
        }
    }

    /// Ends the request: shows how it ended, then answers the planner.
    private func finish(_ status: SignInStatus, result: SignInResult) async {
        guard var waiting = current else { return }
        current = nil
        waiting.timer?.cancel()
        waiting.request.status = status
        if status != .failed { waiting.request.note = nil }
        _ = await presenter?(waiting.request)
        waiting.continuation.resume(returning: .success(result))
    }

    // MARK: Words

    static func expired(_ site: String) -> SignInResult {
        SignInResult(signedIn: false, site: site, message: "They didn't sign in to \(site) in time; the request expired.")
    }

    static func next(site: String, host: String, fields: [SignInField]) -> String {
        let place = Self.site(host) ?? site
        if place != site {
            return "Sent. The page is now a sign-in form on \(place): call request_sign_in again if they should sign in there."
        }
        let wanted = fields == [.code] ? "a one-time code" : fields.contains(.password) ? "the password" : fields.map(name).joined(separator: " and ")
        return "Sent. \(site) now asks for \(wanted): call request_sign_in again so they can enter it on their iPhone."
    }

    static func name(_ field: SignInField) -> String {
        switch field {
        case .username: "the username"
        case .password: "the password"
        case .code: "the code"
        }
    }

    /// The site as people say it: the host in lower case, without "www.".
    static func site(_ host: String) -> String? {
        var site = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if site.hasPrefix("www.") { site.removeFirst(4) }
        return site.isEmpty ? nil : site
    }

    /// The reason on one line, at most 200 characters.
    static func reason(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > 200 ? String(line.prefix(199)) + "…" : line
    }
}
