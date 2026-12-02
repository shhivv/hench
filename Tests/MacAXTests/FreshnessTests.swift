import ApplicationServices
import HostKit
import MacSystem
import XCTest
@testable import MacAX

/// Freshness on synthetic snapshots: windows walked from a fake tree, changed, and walked or read again.
final class FreshnessTests: XCTestCase {
    private var tree: FakeTree!
    private var identities: IdentityRegistry<AXElement>!
    private var window: AXElement!
    private var save: AXElement!
    private var field: AXElement!

    override func setUp() {
        tree = FakeTree()
        identities = IdentityRegistry<AXElement>()
        save = tree.node("AXButton", title: "Save", frame: CGRect(x: 10, y: 10, width: 60, height: 20), actions: ["AXPress"])
        field = tree.node("AXTextField", title: "Name", value: "Ada" as CFString, frame: CGRect(x: 10, y: 40, width: 200, height: 20),
                          settable: ["AXValue", "AXFocused"])
        window = tree.node("AXWindow", title: "Doc", frame: CGRect(x: 0, y: 0, width: 400, height: 300), children: [save, field])
    }

    private func snapshot() -> (Snapshot, TreeWalker) {
        identities.beginObservation()
        let walker = TreeWalker(source: FakeSource(tree), identities: identities)
        walker.walk(window, clip: Rect(x: 0, y: 0, width: 400, height: 300))
        let snapshot = Snapshot(pid: 1, windowID: 7, application: "Fake", window: "Doc", revision: Revision.of(walker.elements),
                                elements: walker.elements)
        return (snapshot, walker)
    }

    /// The element behind `id` read again, as `targetFreshness` reads it.
    private func reread(_ id: String, in snapshot: Snapshot, walker: TreeWalker) -> Element? {
        let expected = snapshot.element(id)!
        return ElementBuilder.build(walker.refs[id]!, id: id, parentID: expected.parentID, attributes: tree.attributes[walker.refs[id]!],
                                    row: walker.rowStates[id], source: FakeSource(tree))
    }

    func testAnUnchangedTargetIsFresh() {
        let (before, walker) = snapshot()
        let id = before.elements.first { $0.name == "Name" }!.id
        XCTAssertTrue(Freshness.target(before.element(id)!, now: reread(id, in: before, walker: walker)).isFresh)
    }

    func testATargetWhoseValueChangedIsStale() {
        let (before, walker) = snapshot()
        let id = before.elements.first { $0.name == "Name" }!.id
        tree.attributes[field]?["AXValue"] = "Grace" as CFString
        guard case .stale(let reason) = Freshness.target(before.element(id)!, now: reread(id, in: before, walker: walker)) else {
            return XCTFail("a changed value must make the target stale")
        }
        XCTAssertTrue(reason.hasSuffix("value"), reason)
    }

    func testATargetThatWasRenamedOrDisabledIsStale() {
        let (before, walker) = snapshot()
        let id = before.elements.first { $0.name == "Save" }!.id
        tree.attributes[save]?["AXTitle"] = "Delete" as CFString
        tree.attributes[save]?["AXEnabled"] = kCFBooleanFalse
        guard case .stale(let reason) = Freshness.target(before.element(id)!, now: reread(id, in: before, walker: walker)) else {
            return XCTFail("a renamed button must be stale")
        }
        XCTAssertTrue(reason.contains("name") && reason.contains("enabled"), reason)
    }

    func testMovingAnElementDoesNotMakeItStale() {
        let (before, walker) = snapshot()
        let id = before.elements.first { $0.name == "Save" }!.id
        tree.attributes[save]?["AXPosition"] = AXElement.axValue(CGPoint(x: 200, y: 200))
        XCTAssertTrue(Freshness.target(before.element(id)!, now: reread(id, in: before, walker: walker)).isFresh)
    }

    func testAGoneTargetIsStale() {
        let (before, _) = snapshot()
        let id = before.elements.first { $0.name == "Save" }!.id
        XCTAssertFalse(Freshness.target(before.element(id)!, now: nil).isFresh)
    }

    func testASheetThatAppearedMakesTheSnapshotChanged() {
        let (before, _) = snapshot()
        let cancel = tree.node("AXButton", title: "Cancel", frame: CGRect(x: 20, y: 20, width: 60, height: 20), actions: ["AXPress"])
        let sheet = tree.node("AXSheet", frame: CGRect(x: 0, y: 0, width: 300, height: 100), children: [cancel])
        tree.attributes[window]?["AXChildren"] = [save.raw, field.raw, sheet.raw] as CFArray
        let (after, _) = snapshot()
        guard case .changed(let changes, let fresh) = Freshness.structural(before, changes: ["AXSheetCreated AXSheet"], now: after) else {
            return XCTFail("new elements after a structural change make the snapshot changed")
        }
        XCTAssertEqual(changes, ["AXSheetCreated AXSheet"])
        XCTAssertTrue(fresh.elements.contains { $0.name == "Cancel" })
        XCTAssertEqual(Set(before.elements.map(\.id)).subtracting(fresh.elements.map(\.id)), [], "ids of what stayed are kept")
    }

    func testAChangeAnnouncedLateIsNotAChange() {
        let (before, _) = snapshot()
        let (after, _) = snapshot()
        XCTAssertTrue(Freshness.structural(before, changes: ["AXFocusedWindowChanged AXWindow"], now: after).isFresh)
        XCTAssertTrue(Freshness.structural(before, changes: [], now: after).isFresh)
    }

    func testRevisionFollowsMeaningNotPlace() {
        let (first, _) = snapshot()
        tree.attributes[field]?["AXPosition"] = AXElement.axValue(CGPoint(x: 100, y: 100))
        let (moved, _) = snapshot()
        XCTAssertEqual(first.revision, moved.revision, "moving an element keeps the revision")
        tree.attributes[field]?["AXValue"] = "Grace" as CFString
        let (edited, _) = snapshot()
        XCTAssertNotEqual(first.revision, edited.revision)
    }

    func testSelectorsResolveInReadingOrderWithinContainers() {
        let other = tree.node("AXButton", title: "Save", frame: CGRect(x: 10, y: 10, width: 60, height: 20), actions: ["AXPress"])
        let group = tree.node("AXGroup", title: "Options", frame: CGRect(x: 0, y: 0, width: 300, height: 100), children: [other])
        tree.attributes[window]?["AXChildren"] = [save.raw, field.raw, group.raw] as CFArray
        let (snapshot, _) = snapshot()
        XCTAssertEqual(ElementSelector(role: "Button", name: "save").select(in: snapshot.elements).count, 2)
        let selector = ElementSelector(role: "AXButton", name: "Save", within: ElementSelector(role: "AXGroup"))
        let inGroup = AXApp.resolve(selector, in: snapshot.elements)
        XCTAssertEqual(inGroup.map(\.parentID), [snapshot.elements.first { $0.name == "Options" }!.id])
        XCTAssertEqual(ElementSelector(nameContains: "am", index: 0).select(in: snapshot.elements).map(\.name), ["Name"])
        XCTAssertEqual(ElementSelector(valueContains: "ad").select(in: snapshot.elements).map(\.name), ["Name"])
    }

    func testObserveQueryFiltersAsArcRendersIt() {
        let (snapshot, _) = snapshot()
        XCTAssertEqual(snapshot.elements.filter { AXApp.matches($0, query: "ada") }.map(\.name), ["Name"])
        XCTAssertEqual(snapshot.elements.filter { AXApp.matches($0, query: "BUTTON") }.map(\.name), ["Save"])
    }
}
