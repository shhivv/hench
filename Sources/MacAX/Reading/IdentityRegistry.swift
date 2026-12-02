import Foundation

/// Element ids ("ax_14") for remote accessibility objects, not their local wrappers.
///
/// An element keeps its id for as long as it keeps appearing: each observation retains the ids seen in the
/// one before it, so an element that drops out of one observation loses its id. Ids are never reused within a
/// window. Keys compare as the objects do (`CFEqual` for `AXElement`), which is what makes ids stable.
final class IdentityRegistry<Key: Hashable> {
    private var ids: [Key: String] = [:]
    private var seen: Set<String> = []
    private var next = 0
    private let prefix: String

    init(prefix: String = "ax_") { self.prefix = prefix }

    /// Start an observation: forget ids not seen in the previous one.
    func beginObservation() {
        ids = ids.filter { seen.contains($0.value) }
        seen.removeAll(keepingCapacity: true)
    }

    func id(for key: Key) -> String {
        if let id = ids[key] {
            seen.insert(id)
            return id
        }
        next += 1
        let id = prefix + String(next)
        ids[key] = id
        seen.insert(id)
        return id
    }

    /// The id the key already has, without marking it seen.
    func existing(_ key: Key) -> String? { ids[key] }

    /// The observation stopped before it met every element (a partial read): what it did not reach has not
    /// gone, so every id is kept for the next one.
    func keepAll() {
        seen.formUnion(ids.values)
    }

    var count: Int { ids.count }
}
