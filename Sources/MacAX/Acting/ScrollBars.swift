import ApplicationServices
import Foundation
import HostKit
import MacSystem

extension AXApp {
    /// Scroll by most of a page by moving a scroll area's scroll bar (arc-cua's `_scroll_by_bar`). It works where
    /// scroll events posted to a background app are ignored (web views) and needs no window on a display. The
    /// area is the innermost one around `near`, else the window's largest; false when none can scroll that way.
    func scrollByBar(_ direction: String, near: Point?, refs: [String: AXElement]) -> Bool {
        let vertical = direction == "UP" || direction == "DOWN"
        let barName = vertical ? "AXVerticalScrollBar" : "AXHorizontalScrollBar"
        var areas: [(area: AXElement, bar: AXElement, bounds: Rect)] = []
        for ref in refs.values {
            let values = ref.values(["AXRole", barName, "AXPosition", "AXSize"])
            guard AXCF.string(values["AXRole"]) == "AXScrollArea", let bar = AXCF.element(values[barName]),
                  let bounds = AXCF.bounds(position: values["AXPosition"], size: values["AXSize"]),
                  (try? bar.settable("AXValue").get()) == true else { continue }
            areas.append((ref, bar, bounds))
        }
        let around = near.map { point in areas.filter { $0.bounds.contains(point) } } ?? []
        let chosen = around.isEmpty ? areas.max { $0.bounds.area < $1.bounds.area } : around.min { $0.bounds.area < $1.bounds.area }
        guard let (area, bar, bounds) = chosen, let position = Self.number(bar) else { return false }
        let viewport = vertical ? bounds.height : bounds.width
        let content = AXCF.elements(area.quick("AXChildren")).compactMap { child -> Double? in
            let values = child.values(["AXPosition", "AXSize"])
            return AXCF.bounds(position: values["AXPosition"], size: values["AXSize"]).map { vertical ? $0.height : $0.width }
        }.max() ?? 0
        guard content > viewport else { return false }
        let step = 0.85 * viewport / (content - viewport)  // Most of a page, in scroll-bar units (0...1).
        let forward = direction == "DOWN" || direction == "RIGHT"
        let target = min(1, max(0, forward ? position + step : position - step))
        if target == position { return true }  // Already at that end.
        return AXUIElementSetAttributeValue(bar.raw, "AXValue" as CFString, target as CFNumber) == .success
    }

    /// After picking a menu item, wait until the choice is committed. AppKit flashes the item and commits about a
    /// third of a second later; until then a popup can show the new item while the app has not received it.
    /// The menu closing (AXMenuClosed in the journal) marks the commit; without notifications, arc-cua's poll of
    /// the item's flash does.
    func waitForMenuToClose(_ item: AXElement, after marker: Int, timeoutMs: Double = 1000) {
        let deadline = HostClock.nowMs() + timeoutMs
        if hub.count != nil {
            var seen = marker
            while HostClock.nowMs() < deadline {
                seen = hub.journal.wait(after: seen, untilMs: deadline)
                if hub.journal.since(marker).contains(where: { $0.notification == "AXMenuClosed" }) { return }
            }
            return
        }
        var flashed = false
        item.setMessagingTimeout(timeout)
        while HostClock.nowMs() < deadline {
            let values = item.values(["AXRole", "AXSelected"])
            if values["AXRole"] == nil { return }  // The menu is gone.
            let selected = AXCF.bool(values["AXSelected"]) == true
            flashed = flashed || selected
            if flashed && !selected {
                Thread.sleep(forTimeInterval: 0.06)  // The choice lands just after the flash.
                return
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }
}
