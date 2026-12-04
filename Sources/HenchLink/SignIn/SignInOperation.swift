import Foundation
import HostEngine
import HostKit

/// The Hench SDK operation `request_sign_in` (docs/hench-link.md, "Signing in from the iPhone"): the planner asks the
/// person to sign in to the site on the browser's page, from their iPhone, and hears back only whether they did. It is
/// registered only when there is a browser to fill (`SignInRelay.offered`), so without one it isn't offered at all.
public enum SignInOperation {
    public static let name = "request_sign_in"

    public static func register(_ registry: OperationRegistry, relay: SignInRelay) {
        guard relay.offered else { return }
        registry.register(OperationSpec(
            name: name, title: "Ask them to sign in from their iPhone",
            description: """
            When the browser's page needs them to sign in (a username and password, or a one-time code), ask them to do it \
            from their iPhone, where Apple Passwords fills it. You never see what they enter: you hear only whether they're \
            signed in. It waits for them, up to 5 minutes. reason: why, in a few words to them ("To check your GitHub \
            notifications"). If it says the site now asks for a code, call it again. Never ask for a password in the chat. \
            If the site only offers a passkey, it can't be done this way: tell them.
            """,
            inputSchema: Schema.object(["reason": Schema.string("Why they should sign in, in a few words to them")], required: ["reason"]),
            opClass: .data, group: .data, openWorld: true
        )) { args, context in
            let reason = try args.string("reason").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reason.isEmpty else { throw HostError.invalidArguments("reason: say why, in a few words to them") }
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: ["reason": .string(reason)]))
            let result = try await relay.request(reason: reason)
            return OperationResult(result.structured, channel: ChannelUse(.data, "iphone"), summary: .string(result.message))
        }
    }
}
