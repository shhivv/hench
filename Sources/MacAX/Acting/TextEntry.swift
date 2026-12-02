import ApplicationServices
import Foundation
import HostKit
import MacSystem

/// Entering text and values. The order: write the value through accessibility (a field's AXValue, a document's
/// selected text); else type it as input events, which `InputDelivering` sends as Unicode key events, then a
/// paste, then raw key codes. A web page sees only typing: an AXValue write changes what a field shows without
/// firing the page's input events, so web fields are always typed.
extension AXApp {
    func enter(_ kind: ActionKind, _ value: JSONValue?, into ref: AXElement, id: String, _ acting: Acting) throws -> ChannelUse {
        guard let value, value != .null else { throw HostError.invalidArguments("\(kind.rawValue) requires an agent-supplied value") }
        let text = ValueCoercion.text(value)
        let source = reader()
        let values = ref.values(["AXRole", "AXFocused"])
        let role = AXCF.string(values["AXRole"]) ?? ""
        let inWeb = acting.state.webIDs.contains(id)
        let isText = AXNames.textRoles.contains(role)
        let editor = isText && ElementBuilder.isTextEditor(ref, focused: AXCF.bool(values["AXFocused"]), source: source)

        if inWeb && isText { return try typeInto(ref, text, acting) }
        if role == "AXTextArea" && editor {
            // A document's text view: inserting as the selection goes through its editing path, so the change
            // is an edit (undoable, saved); typing is the fallback.
            if insertSelectedText(ref, text) { return ChannelUse(.accessibility, "ax.selected_text") }
            return try typeInto(ref, text, acting)
        }
        if kind == .setValue && inWeb {
            if role == "AXDateTimeArea" {
                try setWebDate(ref, value)
                return ChannelUse(.accessibility, "ax.steps")
            }
            if AXNames.webSteppedRoles.contains(role) { return try setBySteps(ref, value, acting) }
        }

        guard (try? ref.settable("AXValue").get()) == true else {
            if editor, acting.input != nil { return try typeInto(ref, text, acting) }
            throw HostError.unsupported("AXValue is not settable on this target")
        }
        if isText && !editor { throw HostError.unsupported("Text target is a label; activate its editor before entering a value") }
        let newValue: CFTypeRef = kind == .typeText ? text as CFString : try ValueCoercion.coerce(value, toMatch: ref.quick("AXValue"))
        let error = AXUIElementSetAttributeValue(ref.raw, "AXValue" as CFString, newValue)
        guard error == .success else {
            if editor, acting.input != nil { return try typeInto(ref, text, acting) }
            throw HostError.unsupported("Setting AXValue failed with error \(error.rawValue)")
        }
        return ChannelUse(.accessibility, "ax.set_value")
    }

    /// Replace a field's text by typing: focus it, select what it holds, type over it.
    func typeInto(_ ref: AXElement, _ text: String, _ acting: Acting) throws -> ChannelUse {
        let input = try acting.requireInput("Typing into this field")
        try? ref.write("AXFocused", kCFBooleanTrue)
        let hadText = !(AXCF.string(ref.quick("AXValue")) ?? "").isEmpty
        if hadText && !selectAll(ref) { _ = try hotkey(KeyChord(key: "A", modifiers: .command), acting) }
        if !text.isEmpty { return try input.type(acting.target, text: text) }
        if hadText { return try input.press(acting.target, chord: KeyChord(key: "BACKSPACE")) }
        return ChannelUse(.accessibility, "ax.focus")
    }

    /// Select all of a field's text through accessibility, where Cmd+A only works in the front app.
    func selectAll(_ field: AXElement) -> Bool {
        field.setMessagingTimeout(timeout)
        let text = AXCF.string(field.quick("AXValue")) ?? ""
        guard let range = AXElement.axValue(CFRange(location: 0, length: (text as NSString).length)) else { return false }
        return AXUIElementSetAttributeValue(field.raw, "AXSelectedTextRange" as CFString, range) == .success
    }

    /// Replace all of a text view's text with `text` as its selected text; true once it reads back.
    func insertSelectedText(_ ref: AXElement, _ text: String) -> Bool {
        guard (try? ref.settable("AXSelectedText").get()) == true, selectAll(ref) else { return false }
        guard AXUIElementSetAttributeValue(ref.raw, "AXSelectedText" as CFString, text as CFString) == .success else { return false }
        return AXCF.string(ref.quick("AXValue")) == text
    }
}
