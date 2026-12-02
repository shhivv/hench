import CryptoKit
import Foundation

/// Actions on an element. The first eleven are arc-cua's (its `act` tool takes these names);
/// the rest are accessibility actions arc-cua folds into CLICK.
public enum ActionKind: String, Codable, CaseIterable, Sendable {
    case click = "CLICK"
    case doubleClick = "DOUBLE_CLICK"
    case rightClick = "RIGHT_CLICK"
    case typeText = "TYPE_TEXT"
    case pressKey = "PRESS_KEY"
    case hotkey = "HOTKEY"
    case scroll = "SCROLL"
    case dragTo = "DRAG_TO"
    case dragBy = "DRAG_BY"
    case setValue = "SET_VALUE"
    case wait = "WAIT"
    case focus = "FOCUS"
    case showMenu = "SHOW_MENU"
    case increment = "INCREMENT"
    case decrement = "DECREMENT"
    case pick = "PICK"
    case confirm = "CONFIRM"
    case cancel = "CANCEL"
    case scrollToVisible = "SCROLL_TO_VISIBLE"

    /// The actions arc-cua's `act` tool accepts.
    public static let arcActions: [ActionKind] = [
        .click, .doubleClick, .rightClick, .typeText, .pressKey, .hotkey, .scroll, .dragTo, .dragBy, .setValue, .wait,
    ]
}

/// One element of a window as the host observed it.
/// `id` is stable while the element exists in its window (arc-cua's "ax_14" style).
public struct Element: Codable, Hashable, Sendable {
    public var id: String
    public var role: String
    public var subrole: String?
    public var name: String
    public var value: JSONValue?
    public var actions: [ActionKind]
    public var enabled: Bool
    public var visible: Bool
    public var focused: Bool
    public var selected: Bool?
    public var expanded: Bool?
    public var parentID: String?
    /// Global screen coordinates.
    public var bounds: Rect?
    /// Where the element came from: "ax", "ocr", "web", "menu"…
    public var source: String
    /// Short, model-visible extras: url, placeholder, row context, identifier, help.
    public var metadata: [String: JSONValue]

    public init(
        id: String, role: String, subrole: String? = nil, name: String = "", value: JSONValue? = nil,
        actions: [ActionKind] = [], enabled: Bool = true, visible: Bool = true, focused: Bool = false,
        selected: Bool? = nil, expanded: Bool? = nil, parentID: String? = nil, bounds: Rect? = nil,
        source: String = "ax", metadata: [String: JSONValue] = [:]
    ) {
        self.id = id; self.role = role; self.subrole = subrole; self.name = name; self.value = value
        self.actions = actions; self.enabled = enabled; self.visible = visible; self.focused = focused
        self.selected = selected; self.expanded = expanded; self.parentID = parentID; self.bounds = bounds
        self.source = source; self.metadata = metadata
    }

    /// A hash of what the element means, not where it is. If it changes between observing and acting,
    /// the element is no longer the one the caller chose (arc-cua's semantic guard).
    public var semanticGuard: String {
        let payload: JSONValue = [
            "role": .string(role), "name": .string(name), "value": value ?? .null, "enabled": .bool(enabled),
            "visible": .bool(visible), "selected": selected.map(JSONValue.bool) ?? .null,
            "expanded": expanded.map(JSONValue.bool) ?? .null, "parent_id": parentID.map(JSONValue.string) ?? .null,
            "source": .string(source), "url": metadata["url"] ?? .null,
        ]
        return HostHash.hex(payload.jsonString(), length: 20)
    }

    /// The element as arc-cua's MCP server renders it: empty and default fields left out.
    public var compact: JSONValue {
        var data: [String: JSONValue] = ["id": .string(id), "role": .string(role)]
        if !name.isEmpty { data["name"] = .string(name) }
        if let value, value != .null, value != .string("") { data["value"] = value }
        if !actions.isEmpty { data["actions"] = .array(actions.map { .string($0.rawValue) }) }
        if focused { data["focused"] = true }
        if selected == true { data["selected"] = true }
        if expanded == true { data["expanded"] = true }
        if !enabled { data["enabled"] = false }
        if let parentID { data["parent"] = .string(parentID) }
        return .object(data)
    }
}

/// One window, read at one moment.
public struct Snapshot: Codable, Sendable {
    public var pid: Int32
    public var windowID: UInt32?
    public var application: String
    public var bundleID: String?
    public var window: String
    /// Changes whenever the window's structure changes (a sheet, window or menu comes or goes).
    public var revision: String
    public var elements: [Element]
    public var capturedAtMs: Int64
    /// Global bounds of the window when it was read.
    public var windowBounds: Rect?
    /// Backend extras: focused element, web areas, modal state, hint for the caller.
    public var context: [String: JSONValue]

    public init(
        pid: Int32, windowID: UInt32?, application: String, bundleID: String? = nil, window: String,
        revision: String, elements: [Element], capturedAtMs: Int64 = HostClock.epochMs(), windowBounds: Rect? = nil,
        context: [String: JSONValue] = [:]
    ) {
        self.pid = pid; self.windowID = windowID; self.application = application; self.bundleID = bundleID
        self.window = window; self.revision = revision; self.elements = elements; self.capturedAtMs = capturedAtMs
        self.windowBounds = windowBounds; self.context = context
    }

    public func element(_ id: String) -> Element? { elements.first { $0.id == id } }
}

/// A running app with a user interface.
public struct AppInfo: Codable, Hashable, Sendable {
    public var pid: Int32
    public var name: String
    public var bundleID: String?
    public var bundlePath: String?
    public var frontmost: Bool
    public var hidden: Bool
    /// "regular", "accessory" or "prohibited".
    public var activationPolicy: String

    public init(pid: Int32, name: String, bundleID: String?, bundlePath: String? = nil, frontmost: Bool, hidden: Bool, activationPolicy: String = "regular") {
        self.pid = pid; self.name = name; self.bundleID = bundleID; self.bundlePath = bundlePath
        self.frontmost = frontmost; self.hidden = hidden; self.activationPolicy = activationPolicy
    }
}

/// A window as the window server and accessibility see it.
public struct WindowInfo: Codable, Hashable, Sendable {
    public var windowID: UInt32
    public var pid: Int32
    public var title: String
    public var onScreen: Bool
    public var minimized: Bool
    public var bounds: Rect?
    public var layer: Int
    /// The window is on a display the host created to work out of sight.
    public var parked: Bool

    public init(windowID: UInt32, pid: Int32, title: String, onScreen: Bool, minimized: Bool = false, bounds: Rect? = nil, layer: Int = 0, parked: Bool = false) {
        self.windowID = windowID; self.pid = pid; self.title = title; self.onScreen = onScreen
        self.minimized = minimized; self.bounds = bounds; self.layer = layer; self.parked = parked
    }
}

/// How an app reacted after an action (arc-cua's SettleReport).
public struct SettleReport: Codable, Hashable, Sendable {
    public var reacted: Bool
    public var timedOut: Bool
    public var elapsedMs: Double
    public var cancelled: Bool

    public init(reacted: Bool, timedOut: Bool, elapsedMs: Double, cancelled: Bool = false) {
        self.reacted = reacted; self.timedOut = timedOut; self.elapsedMs = elapsedMs; self.cancelled = cancelled
    }

    public var compact: JSONValue {
        var data: [String: JSONValue] = ["reacted": .bool(reacted), "timed_out": .bool(timedOut), "elapsed_ms": .number(elapsedMs)]
        if cancelled { data["cancelled"] = true }
        return .object(data)
    }
}

/// The channel ladder: each step uses the most semantic tier that can do it.
public enum ChannelTier: Int, Codable, Comparable, CaseIterable, Sendable {
    /// Files, shell in the host's own pty, EventKit, Contacts, defaults, URL schemes.
    case data = 0
    /// Apple Events from scripting dictionaries, Shortcuts, Safari JavaScript, browser extension.
    case scripting = 1
    /// Accessibility actions: press, set value, menu items.
    case accessibility = 2
    /// Input posted to one process, the app staying in the background.
    case processInput = 3
    /// Brief activation and hardware-level input, then the user's focus restored.
    case foregroundInput = 4
    /// Screen capture and OCR, acting through tier 3 or 4.
    case vision = 5

    public static func < (lhs: ChannelTier, rhs: ChannelTier) -> Bool { lhs.rawValue < rhs.rawValue }

    public var name: String {
        switch self {
        case .data: return "data"
        case .scripting: return "scripting"
        case .accessibility: return "accessibility"
        case .processInput: return "process_input"
        case .foregroundInput: return "foreground_input"
        case .vision: return "vision"
        }
    }
}

/// Which channel carried a step, recorded with every action.
public struct ChannelUse: Codable, Hashable, Sendable {
    public var tier: ChannelTier
    /// The mechanism, such as "ax.press", "skylight.click", "applescript", "shell", "menu".
    public var mechanism: String

    public init(_ tier: ChannelTier, _ mechanism: String) { self.tier = tier; self.mechanism = mechanism }
}

public enum MouseButton: String, Codable, Sendable { case left, right, middle }

/// Where input goes: one process, optionally one of its windows.
public struct InputTarget: Codable, Hashable, Sendable {
    public var pid: Int32
    public var windowID: UInt32?
    /// Global bounds of the window, when known: input points are checked against them.
    public var windowBounds: Rect?

    public init(pid: Int32, windowID: UInt32? = nil, windowBounds: Rect? = nil) {
        self.pid = pid; self.windowID = windowID; self.windowBounds = windowBounds
    }
}

/// Delivers input to an app. MacInput implements it; MacAX and the engine use it when an
/// accessibility action cannot do the job. Points are global screen coordinates.
public protocol InputDelivering: Sendable {
    func click(_ target: InputTarget, at point: Point, button: MouseButton, count: Int, modifiers: KeyModifiers) throws -> ChannelUse
    func drag(_ target: InputTarget, along path: [Point], modifiers: KeyModifiers) throws -> ChannelUse
    func scroll(_ target: InputTarget, at point: Point, dx: Double, dy: Double) throws -> ChannelUse
    func press(_ target: InputTarget, chord: KeyChord) throws -> ChannelUse
    func type(_ target: InputTarget, text: String) throws -> ChannelUse
    /// Run `body` while the target window holds its app's key focus, without raising it or activating the app,
    /// then hand focus back. Menu commands act on the app's key window: a document never made key gets none.
    func withKeyFocus(_ target: InputTarget, _ body: () throws -> Void) throws
}

extension InputDelivering {
    /// Deliverers that cannot lend focus run the body as it is.
    public func withKeyFocus(_ target: InputTarget, _ body: () throws -> Void) throws { try body() }
}

public enum HostHash {
    /// SHA-256 of the text, as lower-case hex, cut to `length` characters.
    public static func hex(_ text: String, length: Int = 64) -> String {
        hex(Data(text.utf8), length: length)
    }

    public static func hex(_ data: Data, length: Int = 64) -> String {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return String(digest.prefix(length))
    }
}

/// Marks the host's own synthetic input, so the kill switch can tell it from the user's.
/// MacInput sets `eventSourceUserData` to `userData` on every event it posts; anything else is the user.
public enum InputMarker {
    /// "THND".
    public static let userData: Int64 = 0x5448_4E44
}
