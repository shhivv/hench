import Foundation

/// Attribute lists and role sets the walk and actions share, as arc-cua's macos_ax defines them.
enum AXNames {
    /// Read for every element in one message.
    static let elementAttributes = [
        "AXRole", "AXTitle", "AXDescription", "AXLabel", "AXHelp", "AXValue", "AXEnabled", "AXFocused",
        "AXSelected", "AXExpanded", "AXIdentifier", "AXURL", "AXPosition", "AXSize", "AXChildren", "AXSubrole",
        "AXModal",
    ]
    /// What a list reports about its rows: only the on-screen ones are walked.
    static let visibleRowAttributes = ["AXVisibleRows", "AXVisibleChildren", "AXHeader"]

    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    /// In web content these toggle on a click; writing their AXValue skips the page's handlers.
    static let webToggleRoles: Set<String> = ["CheckBox", "RadioButton", "Switch", "ToggleButton"]
    /// In web content these are set by stepping, which runs the page's input handlers.
    static let webSteppedRoles: Set<String> = ["AXSlider", "AXIncrementor"]
    static let rowRoles: Set<String> = ["AXRow", "AXCell"]
    /// Text and icons in a list row: a click on them selects the row.
    static let rowContentRoles: Set<String> = ["AXStaticText", "AXImage"]
    /// Containers some apps (Chromium) report a settable value for; setting it does nothing.
    static let containerRoles: Set<String> = ["AXGroup", "AXScrollArea", "AXSplitGroup", "AXWindow", "AXWebArea"]
    /// Kept even without a name or action: they give the snapshot its shape.
    static let structuralRoles: Set<String> = ["AXWindow", "AXGroup", "AXToolbar", "AXMenu"]
    /// Lists, tables and outlines report which rows are on screen; web areas do not.
    static let listRoles: Set<String> = ["AXTable", "AXOutline", "AXList", "AXBrowser", "AXGrid"]
    /// Descendants of these are clipped to their bounds.
    static let clippingRoles: Set<String> = ["AXScrollArea", "AXWebArea"]
    /// Elements that block the rest of their window.
    static let modalRoles: Set<String> = ["AXSheet", "AXDialog", "AXPopover"]
    static let dialogSubroles: Set<String> = ["AXDialog", "AXSystemDialog"]
    /// Never skipped as off-screen: popovers and menus can extend past their window.
    static let unclippedRoles: Set<String> = modalRoles.union(["AXMenu"])
    /// Title-bar buttons: part of the window, not the app's content.
    static let windowControlSubroles: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]

    static func isModal(role: String, attributes: [String: CFTypeRef]?) -> Bool {
        if modalRoles.contains(role) { return true }
        guard let attributes else { return false }
        if let subrole = AXCF.string(attributes["AXSubrole"]), dialogSubroles.contains(subrole) { return true }
        return AXCF.bool(attributes["AXModal"]) == true
    }
}
