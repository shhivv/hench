import AppKit

/// Hench in the menu bar: the H from its icon, as a silhouette the menu bar tints. Clicking it opens the window;
/// right-clicking (or Control-clicking) shows Open, Settings and Quit. The Dock shows Hench only while its window is
/// open (`AppDelegate.showMain` and the window's close), so the menu bar is where it lives otherwise.
@MainActor
final class MenuBarItem: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let open: () -> Void
    private let settings: () -> Void

    init(open: @escaping () -> Void, settings: @escaping () -> Void) {
        self.open = open
        self.settings = settings
        super.init()
        guard let button = item.button else { return }
        button.image = Self.mark(height: 15)
        button.toolTip = "Hench"
        button.setAccessibilityLabel("Hench")
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            open()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Hench", action: #selector(openFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(settingsFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Hench", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        // Shown under the item the way the menu bar shows menus, then taken off so a plain click opens the window.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func openFromMenu() { open() }
    @objc private func settingsFromMenu() { settings() }

    /// The gate H of Hench's icon (design/logo/icon/make_icon.py, the rounded variant), filled, as a template image.
    static func mark(height: CGFloat) -> NSImage {
        let (points, radii) = outline
        let scale = height / 1.12
        let size = NSSize(width: (height * 0.9 / 1.12).rounded(.up) + 2, height: height + 2)
        let image = NSImage(size: size, flipped: false) { rect in
            let at = { (p: CGPoint) in NSPoint(x: rect.midX + p.x * scale, y: rect.midY + p.y * scale) }
            let path = NSBezierPath()
            // From the middle of the last side, round each corner on the way.
            let last = points[points.count - 1], first = points[0]
            path.move(to: at(CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2)))
            for index in points.indices {
                let next = points[(index + 1) % points.count]
                path.appendArc(from: at(points[index]), to: at(next), radius: radii[index] * scale)
            }
            path.close()
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Hench"
        return image
    }

    /// The H's corners (y up, counterclockwise) and the radius at each, in the icon's units: half-width 0.45,
    /// half-height 0.56, openings 0.28 wide, the doorway arched to 0.04 and the notch rounded down to 0.30.
    static let outline: ([CGPoint], [CGFloat]) = {
        let (w, h, g, door, notch) = (0.45, 0.56, 0.14, 0.04, 0.30)
        let points = [(-w, -h), (-g, -h), (-g, door), (g, door), (g, -h), (w, -h),
                      (w, h), (g, h), (g, notch), (-g, notch), (-g, h), (-w, h)].map { CGPoint(x: $0.0, y: $0.1) }
        let radii: [CGFloat] = [0.10, 0.05, g, g, 0.05, 0.10, 0.10, 0.05, g, g, 0.05, 0.10]
        return (points, radii)
    }()
}
