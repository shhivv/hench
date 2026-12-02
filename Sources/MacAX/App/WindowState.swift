import Foundation
import HostKit
import MacSystem

/// How the next observation of a window reads it.
enum ReadPlan: String {
    /// One message per element (the public path).
    case batched
    /// The whole window in one hierarchy message: it showed no list or web area last time.
    case whole
    /// One message per element for the window's structure, one hierarchy message per on-screen list row.
    case rows
}

/// What the host remembers about one window between observations: element ids are numbered per window, and
/// actions on any snapshot of the window use the references of its latest observation.
final class WindowState {
    let identities = IdentityRegistry<AXElement>()
    var refs: [String: AXElement] = [:]
    var rowStates: [String: RowState] = [:]
    var webIDs: Set<String> = []
    var modalRoots: [ModalRoot] = []
    /// Unknown until the window has been read once.
    var plan: ReadPlan?
    /// Reading the window whole read far more than it shows, or failed: it is not read whole again.
    var notWhole = false
    /// Web areas whose notifications the hub already counts.
    var watchedWebAreas: Set<String> = []
    /// Action names of the window's elements, for the hierarchy path.
    let actionNames = ActionNameCache()
}

/// Which path observations use.
public enum ReadPreference: String, Sendable {
    /// The private whole-subtree read where it helps, batched reads elsewhere.
    case automatic
    /// Batched reads only (public APIs).
    case batched
    /// Like automatic, but fail with `private_api_unavailable` rather than read without the private API.
    case hierarchy
}
