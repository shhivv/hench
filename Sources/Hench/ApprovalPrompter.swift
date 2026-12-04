import AppKit
import HostEngine
import HostKit

/// Asks the person at the Mac about actions the host's policy will not run without them, for every caller of Hench
/// SDK. A planner can never approve its own actions; this panel is how the person does. It floats without taking
/// focus, and has no default button, so nothing typed into another app can approve by accident.
///
/// Hench's own window asks about its own work too: while it is in front showing the work that asks, the panel stays
/// away, so the person is asked once on this computer. (The iPhone is asked as well; the first answer wins.)
@MainActor
final class ApprovalPrompter {
    /// Who approvals from this panel come from, in task reports and the audit log.
    static let approver = Caller(.local, name: "app:person")
    /// While Hench's window is in front, how long a new request waits for it to show the request (it follows the
    /// conversation a moment behind) before the panel shows instead.
    nonisolated static let windowGrace: TimeInterval = 2

    /// Where Hench's own window stands: in front, showing the work (not settings), and the approval it shows there.
    struct Window: Equatable {
        var inFront = false
        var shows: String?
    }

    private let host: ActionHost
    private let window: () -> Window
    private var panels: [String: NSPanel] = [:]
    private var timer: Timer?

    init(host: ActionHost, window: @escaping () -> Window = { Window() }) {
        self.host = host
        self.window = window
    }

    /// The panels to close (decided, expired or cancelled elsewhere, or shown in Hench's window now) and the requests to
    /// show one for, in order.
    nonisolated static func changes(pending: [ApprovalRequest], open: Set<String>, window: Window,
                                    now: Int64) -> (close: Set<String>, show: [ApprovalRequest]) {
        let ids = Set(pending.map(\.id))
        let close = open.filter { !ids.contains($0) || $0 == window.shows }
        let show = pending.filter { request in
            !open.contains(request.id) && request.id != window.shows
                && (!window.inFront || now - request.createdAtMs >= Int64(windowGrace * 1000))
        }
        return (close, show)
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        panels.values.forEach { $0.close() }
        panels.removeAll()
    }

    private func refresh() async {
        let pending = await host.approvals.pending()
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let changes = Self.changes(pending: pending, open: Set(panels.keys), window: window(), now: now)
        for id in changes.close {
            panels[id]?.close()
            panels[id] = nil
        }
        for request in changes.show where panels[request.id] == nil {
            panels[request.id] = show(request, stackedBelow: panels.count)
        }
    }

    private func decide(_ request: ApprovalRequest, approve: Bool) {
        if approve, OwnerCheck.needed(request.risks.map(\.rawValue)) {
            // A purchase or a deletion: Touch ID or the password first. The panel stays if they don't.
            Task { @MainActor [weak self] in
                guard await OwnerCheck.confirm(request.summary) else { return }
                self?.record(request, approve: true)
            }
            return
        }
        record(request, approve: approve)
    }

    private func record(_ request: ApprovalRequest, approve: Bool) {
        panels[request.id]?.close()
        panels[request.id] = nil
        Task {
            do {
                if let taskID = request.taskID {
                    _ = try await host.tasks.respond(taskID, .approval(approve: approve, actionHash: approve ? request.actionHash : nil, signature: nil),
                                                     from: Self.approver)
                } else if approve {
                    try await host.approvals.approve(id: request.id, actionHash: request.actionHash)
                } else {
                    try await host.approvals.deny(id: request.id)
                }
                Log.info("approval \(request.id) \(approve ? "approved" : "denied") for \(request.op ?? "action")")
            } catch {
                Log.info("approval \(request.id) could not be recorded: \(error)")
            }
        }
    }

    private func show(_ request: ApprovalRequest, stackedBelow index: Int) -> NSPanel {
        let width: CGFloat = 380
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 10),
                            styleMask: [.titled, .nonactivatingPanel, .utilityWindow, .hudWindow], backing: .buffered, defer: false)
        panel.title = "Hench needs your OK"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Fades in when it asks and out when it's answered, as a utility panel does.
        panel.animationBehavior = .utilityWindow

        let summary = NSTextField(wrappingLabelWithString: request.summary)
        summary.font = .systemFont(ofSize: 13, weight: .semibold)
        var details: [String] = []
        if let op = request.op { details.append("Action: \(op)") }
        if let target = request.target { details.append("App: \(target)") }
        if !request.risks.isEmpty { details.append("Risk: \(request.risks.map(\.rawValue).joined(separator: ", "))") }
        let expires = Date(timeIntervalSince1970: Double(request.expiresAtMs) / 1000)
        details.append("Expires \(expires.formatted(date: .omitted, time: .shortened)) if you do nothing")
        let detail = NSTextField(wrappingLabelWithString: details.joined(separator: "\n"))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor

        let deny = NSButton(title: "Don’t Allow", target: nil, action: nil)
        let allow = NSButton(title: "Allow", target: nil, action: nil)
        // No key equivalents: Return and Escape typed into another app must not decide.
        deny.keyEquivalent = ""
        allow.keyEquivalent = ""
        deny.onClick { [weak self] in self?.decide(request, approve: false) }
        allow.onClick { [weak self] in self?.decide(request, approve: true) }
        let buttons = NSStackView(views: [NSView(), deny, allow])
        buttons.orientation = .horizontal

        let stack = NSStackView(views: [summary, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
        ])
        panel.contentView = content
        panel.setContentSize(content.fittingSize)

        if let screen = NSScreen.main?.visibleFrame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 16, y: screen.maxY - size.height - 16 - CGFloat(index) * (size.height + 8)))
        }
        panel.orderFrontRegardless()
        return panel
    }
}

private final class ClickHandler: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

private nonisolated(unsafe) var clickHandlerKey: UInt8 = 0

private extension NSButton {
    func onClick(_ action: @escaping () -> Void) {
        let handler = ClickHandler(action)
        objc_setAssociatedObject(self, &clickHandlerKey, handler, .OBJC_ASSOCIATION_RETAIN)
        target = handler
        self.action = #selector(ClickHandler.fire)
    }
}
