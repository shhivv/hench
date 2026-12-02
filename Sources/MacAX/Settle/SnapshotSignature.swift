import Foundation
import HostKit

/// Whether an action changed what a window shows (arc-cua's snapshot_signature). Accessibility elements count
/// their value and state; recognised text counts only its place, since OCR passes vary on the same pixels.
enum SnapshotSignature {
    static func of(_ snapshot: Snapshot) -> [String] {
        snapshot.elements.filter(\.visible).map { element in
            let actions = element.actions.map(\.rawValue).joined(separator: ",")
            if element.source == "macos_ocr" || element.source == "ocr" {
                return [element.id, element.role, element.source, actions].joined(separator: "|")
            }
            let value = element.value.map { $0.stringValue ?? $0.jsonString() } ?? "None"
            let flags = [element.focused ? "1" : "0", element.selected.map { $0 ? "1" : "0" } ?? "-", element.expanded.map { $0 ? "1" : "0" } ?? "-"]
            return ([element.id, element.role, element.source, value] + flags + [actions]).joined(separator: "|")
        }.sorted()
    }
}
