import Foundation
import HostKit
import Security

// Composio reaches the person's online accounts (Gmail first) through their APIs, so Aero can read and send email
// without driving a mail app's window. Aero talks to Composio's REST API itself (rather than handing the planner
// Composio's own MCP server), so every email action is an Aero SDK operation: it passes Aero's policy, a send waits
// for the person's approval on their phone, and it is in the ledger.

/// The Composio project key, and who the person is to Composio (an id made once and kept with the key).
public struct ComposioAccount: Codable, Sendable, Equatable {
    public var apiKey: String
    public var userID: String

    public init(apiKey: String, userID: String) {
        self.apiKey = apiKey; self.userID = userID
    }

    enum CodingKeys: String, CodingKey {
        case apiKey = "api_key", userID = "user_id"
    }
}

/// The account, kept in the Keychain for the app that saved it.
public enum ComposioKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.aero.composio",
        kSecAttrAccount as String: "account",
    ]

    public static func load() -> ComposioAccount? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(ComposioAccount.self, from: data)
    }

    /// Saves the key; the user id stays what it was, or is made now.
    @discardableResult
    public static func save(apiKey: String) throws -> ComposioAccount {
        let account = ComposioAccount(apiKey: apiKey, userID: load()?.userID ?? "aero-\(UUID().uuidString.lowercased())")
        let data = try JSONEncoder().encode(account)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw HostError(.internalError, "The Keychain refused the key (\(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")).")
        }
        return account
    }

    public static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// Composio's REST API (v3.1), for one person.
public struct ComposioClient: Sendable {
    public static let defaultBase = URL(string: "https://backend.composio.dev/api/v3.1/")!

    public let account: ComposioAccount
    let base: URL
    let session: URLSession

    public init(account: ComposioAccount, base: URL = ComposioClient.defaultBase, session: URLSession = .shared) {
        self.account = account; self.base = base; self.session = session
    }

    /// Runs one of a toolkit's tools (such as GMAIL_FETCH_EMAILS) as the person; returns its `data`.
    public func execute(_ slug: String, _ arguments: [String: JSONValue]) async throws -> JSONValue {
        let reply = try await send("POST", "tools/execute/\(slug)", body: ["user_id": .string(account.userID), "arguments": .object(arguments)])
        if reply["successful"]?.boolValue == false {
            throw HostError(.commandFailed, Self.explain(reply["error"]?.stringValue ?? "Composio couldn't run \(slug)."))
        }
        return reply["data"] ?? [:]
    }

    /// A link where the person connects a toolkit's account (for "gmail", their Google sign-in).
    public func connectLink(toolkit: String) async throws -> String {
        let session = try await send("POST", "tool_router/session", body: ["user_id": .string(account.userID)])
        guard let id = session["session_id"]?.stringValue else { throw HostError(.internalError, "Composio didn't start a session.") }
        let link = try await send("POST", "tool_router/session/\(id)/link", body: ["toolkit": .string(toolkit)])
        guard let url = link["redirect_url"]?.stringValue else { throw HostError(.internalError, "Composio didn't return a link.") }
        return url
    }

    /// The person's connection for a toolkit: "ACTIVE" when it can be used, another Composio status, or nil when
    /// there is none.
    public func connectionStatus(toolkit: String) async throws -> String? {
        let reply = try await send("GET", "connected_accounts", query: [
            URLQueryItem(name: "user_ids", value: account.userID), URLQueryItem(name: "toolkit_slugs", value: toolkit),
        ])
        let statuses = (reply["items"]?.arrayValue ?? []).compactMap { $0["status"]?.stringValue }
        return statuses.contains("ACTIVE") ? "ACTIVE" : statuses.first
    }

    func send(_ method: String, _ path: String, body: JSONValue? = nil, query: [URLQueryItem] = []) async throws -> JSONValue {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue(account.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw HostError(.targetUnavailable, "Aero couldn't reach Composio: \(error.localizedDescription)")
        }
        let reply = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = reply["error"]?["message"]?.stringValue ?? reply["message"]?.stringValue ?? "HTTP \(status)"
            switch status {
            case 401, 403: throw HostError(.permissionDenied, "Composio refused Aero's key: \(message)")
            case 404: throw HostError(.notFound, Self.explain(message))
            case 429: throw HostError(.timeout, "Composio is limiting requests right now. Try again in a minute.")
            default: throw HostError(.commandFailed, Self.explain(message))
            }
        }
        return reply
    }

    /// Composio's message, with what to do when the account isn't connected.
    static func explain(_ message: String) -> String {
        let lowered = message.lowercased()
        if lowered.contains("connected account") || lowered.contains("no connection") || lowered.contains("not connected") {
            return "\(message) Their account isn't connected yet: call email_connect and send them the link."
        }
        return message
    }
}
