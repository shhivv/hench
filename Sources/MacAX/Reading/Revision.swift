import Foundation
import HostKit

/// A window's revision (arc-cua's): a hash of each element's id, role, name, value, state and parent, so any
/// change a caller could act on gives a new revision while moving or resizing the window does not.
enum Revision {
    static func of(_ elements: [Element]) -> String {
        var text = ""
        text.reserveCapacity(elements.count * 48)
        for element in elements {
            let value: String
            switch element.value {
            case nil, .null?: value = "~"
            case .string(let string)?: value = "s" + string
            case let other?: value = other.jsonString()
            }
            let fields = [
                element.id, element.role, element.name, value, flag(element.enabled), flag(element.focused),
                element.selected.map(flag) ?? "~", element.expanded.map(flag) ?? "~", element.parentID ?? "~",
            ]
            // Unit and record separators, which accessibility text does not contain in practice.
            text += fields.joined(separator: "\u{1F}") + "\u{1E}"
        }
        return HostHash.hex(text)
    }

    private static func flag(_ value: Bool) -> String { value ? "1" : "0" }
}
