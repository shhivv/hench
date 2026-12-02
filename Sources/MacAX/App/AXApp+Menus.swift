import ApplicationServices
import Foundation
import HostKit
import MacSystem

extension HostError.Code {
    /// arc-cua's code when the menu bar has no command at a path (proposed for HostKit).
    public static let commandNotFound: HostError.Code = "command_not_found"
}

extension AXApp {
    /// The app's menu bar as commands, read as it is now, Apple menu left out; `query` keeps commands whose path
    /// contains it.
    public func commands(query: String? = nil) throws -> [MenuCommand] {
        try checkRunning()
        return try sync { try menus.commands(query: query) }
    }

    /// Run the menu command at `path`, found in the menu as it is now, with the app left in the background. It is
    /// pressed even when it reads as disabled: AppKit updates an item's state only when its menu opens, so a menu
    /// never opened can report an available command as disabled; pressing one really disabled does nothing.
    /// In an app that has never been active, commands aimed at a document (Save As…, Page Setup…) are disabled
    /// and do nothing, by accessibility or a posted shortcut alike, until the app has been brought forward.
    @discardableResult
    public func runCommand(path: [String]) throws -> ChannelUse {
        try checkRunning()
        guard !path.isEmpty else { throw HostError.invalidArguments("A menu path names each menu down to the command") }
        return try sync {
            guard let item = try menus.item(at: path) else {
                throw HostError(.commandNotFound, "No menu command \"\(path.joined(separator: " > "))\"")
            }
            if AXCF.bool(item.attributes["AXEnabled"]) == false {
                log.info("ax menu \(path.joined(separator: " > "), privacy: .public) reads disabled pid=\(self.pid, privacy: .public); pressed anyway")
            }
            try pressDelivered(item.element, "AXPress")
            return ChannelUse(.accessibility, "menu")
        }
    }

    /// The path of the enabled menu item a Command chord runs, nil when none has it.
    public func menuPath(for chord: KeyChord) throws -> [String]? {
        try checkRunning()
        return try sync { try menus.item(for: chord)?.path }
    }

    var menus: MenuReader { MenuReader(app: element, timeout: timeout) }

    /// Perform an action. An app that runs a modal loop in its handler (an alert) answers only after the loop
    /// ends, so a timeout means the action was delivered and is running, not that it failed; reporting a failure
    /// would make the caller do it twice.
    func pressDelivered(_ element: AXElement, _ action: String) throws {
        element.setMessagingTimeout(timeout)
        let error = AXUIElementPerformAction(element.raw, action as CFString)
        switch error {
        case .success: return
        case .cannotComplete:
            log.debug("\(action, privacy: .public) timed out pid=\(self.pid, privacy: .public); treated as delivered")
        default:
            throw AXFailure(error, "perform \(action)").hostError
        }
    }
}
