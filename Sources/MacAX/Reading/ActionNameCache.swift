import Foundation
import MacSystem

/// Each element's accessibility action names, kept for as long as the element stays in its window. No attribute
/// carries them, so even a whole-subtree read leaves one message per element for its actions; an element's
/// actions do not change while it exists (a button keeps AXPress when disabled), so they are read once.
/// Used on the hierarchy path only; the batched path reads them every time, as arc-cua does.
final class ActionNameCache {
    private var names: [AXElement: [String]] = [:]
    private var touched: Set<AXElement> = []
    private(set) var hits = 0

    func names(of element: AXElement, read: () -> [String]?) -> [String] {
        touched.insert(element)
        if let cached = names[element] {
            hits += 1
            return cached
        }
        // A read the app did not answer is not kept.
        guard let fresh = read() else { return [] }
        names[element] = fresh
        return fresh
    }

    /// Start an observation: counts start again and elements not met in it are forgotten at `end`.
    func begin() {
        touched = []
        hits = 0
    }

    /// Forget elements the observation did not meet: they are gone or out of sight.
    func end() {
        names = names.filter { touched.contains($0.key) }
    }

    var count: Int { names.count }
}
