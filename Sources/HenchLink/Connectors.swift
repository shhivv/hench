import Foundation
import HostEngine
import HostKit

/// The connectors on their Claude account (claude.ai: Gmail, and whatever else they add there), which the planner's
/// Claude Code brings along with Hench's own tools. Their tools run at the connector, not in Hench, so Hench's policy
/// never sees them: reading is free, and the rest goes through Claude Code's permission gate (`connector_gate`), which
/// asks them on their iPhone before anything is sent, bought or deleted, as Hench's own tools do.
public enum Connectors {
    /// Claude Code's prefix for a claude.ai connector's tools: `mcp__claude_ai_Gmail__search_threads`.
    public static let prefix = "mcp__claude_ai_"
    public static let gmail = "Gmail"

    /// Gmail tools used without asking: reading, drafts (they look them over and send them themselves), labels
    /// (archiving, marking read), and undoing the trash or spam.
    public static let gmailFree = [
        "search_threads", "get_thread", "get_message", "list_labels", "list_drafts", "get_draft", "download_gmail_attachment",
        "create_draft", "update_draft", "label_message", "label_thread", "unlabel_message", "unlabel_thread",
        "update_message_labels", "untrash_message", "untrash_thread", "unmark_message_spam", "unmark_thread_spam",
    ]
    /// What a turn of Hench's own may use: reading only.
    public static let gmailReading = [
        "search_threads", "get_thread", "get_message", "list_labels", "list_drafts", "get_draft", "download_gmail_attachment",
    ]
    /// What a turn of Hench's own never does: sending, the trash, spam.
    public static let gmailChanging = [
        "send_message", "reply", "forward", "trash_message", "trash_thread", "mark_message_spam", "mark_thread_spam",
        "create_label", "update_label",
    ]
    /// Never: deleting for good, and marking mail sensitive.
    public static let gmailNever = ["delete_draft", "delete_label", "apply_sensitive_message_label", "apply_sensitive_thread_label"]

    /// `mcp__claude_ai_Gmail__name`.
    public static func gmailTool(_ name: String) -> String { prefix + gmail + "__" + name }

    /// The connector and the tool's own name of a connector's tool: ("Gmail", "send_message").
    public static func split(_ tool: String) -> (connector: String, name: String)? {
        guard tool.hasPrefix(prefix) else { return nil }
        let parts = tool.dropFirst(prefix.count).components(separatedBy: "__")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0].replacingOccurrences(of: "_", with: " "), parts[1])
    }

    /// What the gate does with a call.
    public enum Decision: Equatable, Sendable {
        case allow
        /// Asks them first: the risk, and what it will do, as the approval says it.
        case ask(RiskCategory, String)
        case refuse(String)
    }

    /// Reading and anything without a risk goes ahead; sending, buying and deleting ask them; Hench's own tools (never
    /// asked about: Claude Code is told which it may use) and what Hench never does are refused.
    public static func decide(_ tool: String, _ input: JSONValue) -> Decision {
        guard let (connector, name) = split(tool) else { return .refuse("Hench doesn't offer that.") }
        if connector == gmail {
            if gmailNever.contains(name) { return .refuse("Hench doesn't do that in Gmail.") }
            switch name {
            case "send_message":
                if input["draftId"]?.stringValue != nil { return .ask(.send, "Sends a draft from Gmail") }
                return .ask(.send, describe(to: addresses(input, "to") + addresses(input, "cc"), subject: input["subject"]?.stringValue,
                                            body: text(input, "body", "htmlBody")))
            case "reply":
                let who = input["replyAll"]?.boolValue == true ? "Reply to everyone on it" : "Reply"
                let to = addresses(input, "to")
                return .ask(.send, describe(to: to, subject: nil, body: text(input, "body", "htmlBody"), lead: to.isEmpty ? who : nil))
            case "forward":
                return .ask(.send, describe(to: addresses(input, "to") + addresses(input, "cc"), subject: nil,
                                            body: text(input, "forwardText", "htmlBody"), lead: "Forward"))
            case "trash_message": return .ask(.delete, "Moves an email to the Trash in Gmail")
            case "trash_thread": return .ask(.delete, "Moves a conversation to the Trash in Gmail")
            default: break
            }
        }
        if let risk = risk(of: name) {
            return .ask(risk, "\(connector): \(name.replacingOccurrences(of: "_", with: " "))\(summary(input).map { " (\($0))" } ?? "")")
        }
        return .allow
    }

    /// The risk a tool's name speaks of ("delete_page", "create_order", "post_message"); none for one that reads.
    static func risk(of name: String) -> RiskCategory? {
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        let all = Set(words)
        if let first = words.first, ["get", "list", "search", "read", "find", "fetch", "query", "download", "view", "describe"].contains(first) {
            return nil
        }
        if !all.isDisjoint(with: ["buy", "purchase", "pay", "checkout", "order", "subscribe", "donate", "renew", "upgrade"]) { return .purchase }
        if !all.isDisjoint(with: ["delete", "remove", "erase", "trash", "discard", "destroy", "purge"]) { return .delete }
        if !all.isDisjoint(with: ["send", "post", "publish", "share", "forward", "reply", "tweet", "invite"]) { return .send }
        return nil
    }

    static func addresses(_ input: JSONValue, _ key: String) -> [String] {
        input[key]?.arrayValue?.compactMap(\.stringValue) ?? input[key]?.stringValue.map { [$0] } ?? []
    }

    /// The plain text of a body, or of an HTML one without its tags.
    static func text(_ input: JSONValue, _ plain: String, _ html: String) -> String {
        if let text = input[plain]?.stringValue, !text.isEmpty { return text }
        guard let markup = input[html]?.stringValue else { return "" }
        return markup.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// "Email to Sam, Alex: “Dinner”. See you at 8" as the approval says it.
    static func describe(to: [String], subject: String?, body: String, lead: String? = nil) -> String {
        let who = lead ?? (to.isEmpty ? "Email" : "Email to \(to.prefix(3).joined(separator: ", "))\(to.count > 3 ? " and \(to.count - 3) more" : "")")
        let named = lead != nil && !to.isEmpty ? "\(who) to \(to.prefix(3).joined(separator: ", "))" : who
        let opening = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? body
        let preview = opening.count > 90 ? String(opening.prefix(89)) + "…" : opening
        if let subject, !subject.isEmpty { return "\(named): “\(subject)”. \(preview)" }
        return preview.isEmpty ? named : "\(named): \(preview)"
    }

    /// A few of a call's plain values, for an approval about a tool Hench knows nothing else of.
    static func summary(_ input: JSONValue) -> String? {
        guard let fields = input.objectValue else { return nil }
        let parts = fields.keys.sorted().compactMap { key -> String? in
            guard let value = fields[key]?.stringValue, !value.isEmpty else { return nil }
            return "\(key): \(StepDescriber.trim(value, 40))"
        }.prefix(3)
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// Claude Code's permission gate for the connectors' tools (`--permission-prompt-tool`): Claude Code calls it, never
/// the planner, before a connector tool it may not use without asking. It answers as Claude Code expects, `{behavior:
/// "allow", updatedInput}` or `{behavior: "deny", message}`, asking them on their iPhone first when the call sends,
/// buys or deletes.
public enum ConnectorGate {
    public static let name = "connector_gate"

    public static func register(_ registry: OperationRegistry) {
        registry.register(OperationSpec(
            name: name, title: "Check a connector's action",
            description: "Claude Code's permission gate for the tools of connectors on their Claude account. Not for the planner.",
            inputSchema: Schema.object([
                "tool_name": Schema.string(), "input": ["type": "object"], "tool_use_id": Schema.string(),
            ], required: ["tool_name", "input"]),
            opClass: .data, group: .system
        )) { args, context in
            let tool = try args.string("tool_name")
            let input = args.values["input"] ?? [:]
            func allow() -> OperationResult { OperationResult(["behavior": "allow", "updatedInput": input]) }
            func deny(_ message: String) -> OperationResult { OperationResult(["behavior": "deny", "message": .string(message)]) }
            switch Connectors.decide(tool, input) {
            case .allow:
                return allow()
            case .refuse(let why):
                return deny(why)
            case .ask(let risk, let action):
                let connector = Connectors.split(tool)?.connector ?? "a connector"
                var request = PolicyRequest(op: tool, opClass: .data, args: input.objectValue ?? [:], target: PolicyTarget(name: connector),
                                            risks: [risk])
                request.action = action
                do {
                    try await context.authorize(request)
                    return allow()
                } catch {
                    return deny(HostError.from(error).message)
                }
            }
        }
    }
}
