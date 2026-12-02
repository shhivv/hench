import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// The list, table or outline row an element is inside: the row carries the selection its text shows.
struct RowState: Hashable {
    var selected: Bool?
}

/// Turns one element's attributes into an `Element`, with the actions it offers (arc-cua's `_element_from_ref`).
/// Returns nil for anonymous containers with nothing to show or do; their children are still walked.
enum ElementBuilder {
    static func build(
        _ element: AXElement, id: String, parentID: String?, attributes given: [String: CFTypeRef]?, row: RowState?,
        source: NodeSource
    ) -> Element? {
        let batched = given != nil
        // Batched reads unsupported: one message per attribute, as arc falls back.
        let attributes = given ?? Dictionary(uniqueKeysWithValues: AXNames.elementAttributes.compactMap { name in
            source.attribute(name, of: element).map { (name, $0) }
        })
        guard let role = AXCF.string(attributes["AXRole"]), !role.isEmpty else { return nil }

        let help = AXCF.string(attributes["AXHelp"])
        let name = [AXCF.string(attributes["AXTitle"]), AXCF.string(attributes["AXLabel"]), AXCF.string(attributes["AXDescription"]), help]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let rawValue = attributes["AXValue"]
        let value = AXCF.coerceValue(rawValue)
        var selected = AXCF.bool(attributes["AXSelected"])
        if selected == nil, let rowSelected = row?.selected { selected = rowSelected }
        let bounds = AXCF.bounds(position: attributes["AXPosition"], size: attributes["AXSize"])
        let actionNames = Set(source.actionNames(of: element))

        var capabilities: [ActionKind] = []
        // Text in a list, table or outline row has no press action, but a click on it selects the row.
        let rowText = row != nil && AXNames.rowContentRoles.contains(role)
        let isText = AXNames.textRoles.contains(role)
        if actionNames.contains("AXPress") || (bounds != nil && (isText || actionNames.contains("AXOpen") || rowText)) {
            capabilities.append(.click)
        }
        if actionNames.contains("AXOpen"), bounds != nil { capabilities.append(.doubleClick) }
        if actionNames.contains("AXShowMenu"), bounds != nil { capabilities.append(.rightClick) }
        // An element without a value has no settable value; skip that message.
        let settable = (rawValue != nil || !batched) && source.isSettable("AXValue", of: element)
        let editor = isText && isTextEditor(element, focused: AXCF.bool(attributes["AXFocused"]), source: source)
        if settable && editor { capabilities.append(.typeText) }
        // Capability comes from accessibility itself, not a role allowlist.
        if settable && (!isText || editor) && !AXNames.containerRoles.contains(role) { capabilities.append(.setValue) }

        let hasValue = value.map { $0 != .string("") } ?? false
        guard !name.isEmpty || hasValue || !capabilities.isEmpty || AXNames.structuralRoles.contains(role) else { return nil }

        var metadata: [String: JSONValue] = [:]
        if let kind = AXCF.valueKind(rawValue) { metadata["value_type"] = .string(kind) }
        if settable { metadata["ax_value_settable"] = true }
        if isText { metadata["text_editable"] = .bool(editor) }
        if let identifier = AXCF.string(attributes["AXIdentifier"]), !identifier.isEmpty { metadata["identifier"] = .string(identifier) }
        let subrole = AXCF.string(attributes["AXSubrole"])
        if let subrole, AXNames.windowControlSubroles.contains(subrole) {
            metadata["window_control"] = .string(String(subrole.dropFirst(2).dropLast("Button".count)).lowercased())
        }
        if let url = urlString(attributes["AXURL"]) { metadata["url"] = .string(url) }
        if let help, !help.isEmpty, help != name { metadata["help"] = .string(String(help.prefix(300))) }
        let extra = actionNames.subtracting(["AXPress", "AXOpen", "AXShowMenu", "AXScrollToVisible"])
        if !extra.isEmpty { metadata["ax_actions"] = .array(extra.sorted().map(JSONValue.string)) }

        return Element(
            id: id, role: role.hasPrefix("AX") ? String(role.dropFirst(2)) : role, subrole: subrole, name: name, value: value,
            actions: capabilities, enabled: AXCF.bool(attributes["AXEnabled"]) ?? true, visible: true,
            focused: AXCF.bool(attributes["AXFocused"]) ?? false, selected: selected, expanded: AXCF.bool(attributes["AXExpanded"]),
            parentID: parentID, bounds: bounds, source: "macos_ax", metadata: metadata
        )
    }

    /// Item labels can claim a writable AXValue without committing edits; an editor also has focus or a
    /// settable focus or selection.
    static func isTextEditor(_ element: AXElement, focused: Bool?, source: NodeSource) -> Bool {
        if focused == true { return true }
        return source.isSettable("AXFocused", of: element) || source.isSettable("AXSelectedTextRange", of: element)
    }

    /// File-reference URLs are opaque ids; resolve them to the path they stand for.
    static func urlString(_ value: CFTypeRef?) -> String? {
        guard let value else { return nil }
        if let url = value as? URL {
            if url.isFileURL, let resolved = (url as NSURL).filePathURL { return resolved.absoluteString }
            return url.absoluteString
        }
        return AXCF.string(value)
    }
}
