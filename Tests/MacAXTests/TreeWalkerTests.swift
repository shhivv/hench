import ApplicationServices
import HostKit
import MacSystem
import XCTest
@testable import MacAX

final class TreeWalkerTests: XCTestCase {
    private func walk(_ tree: FakeTree, root: AXElement, clip: CGRect, source: FakeSource? = nil) -> TreeWalker {
        let walker = TreeWalker(source: source ?? FakeSource(tree), identities: IdentityRegistry<AXElement>())
        walker.walk(root, clip: Rect(x: clip.minX, y: clip.minY, width: clip.width, height: clip.height))
        return walker
    }

    func testKeepsNamedAndActionableElementsAndPassesThroughAnonymousOnes() {
        let tree = FakeTree()
        let button = tree.node("AXButton", title: "OK", frame: CGRect(x: 10, y: 10, width: 50, height: 20), actions: ["AXPress"])
        let unnamedImage = tree.node("AXImage", frame: CGRect(x: 70, y: 10, width: 20, height: 20))
        let wrapper = tree.node("AXSplitGroup", frame: CGRect(x: 0, y: 0, width: 400, height: 300), children: [button, unnamedImage])
        let window = tree.node("AXWindow", title: "Doc", frame: CGRect(x: 0, y: 0, width: 400, height: 300), children: [wrapper])
        let walker = walk(tree, root: window, clip: CGRect(x: 0, y: 0, width: 400, height: 300))
        XCTAssertEqual(walker.elements.map(\.role), ["Window", "Button"])
        let ok = walker.elements[1]
        XCTAssertEqual(ok.name, "OK")
        XCTAssertEqual(ok.actions, [.click])
        XCTAssertEqual(ok.parentID, walker.elements[0].id, "the anonymous split group is passed through")
        XCTAssertEqual(ok.bounds, Rect(x: 10, y: 10, width: 50, height: 20))
    }

    func testSkipsWhatIsScrolledOutOfSight() {
        let tree = FakeTree()
        let visible = tree.node("AXStaticText", value: "shown" as CFString, frame: CGRect(x: 0, y: 10, width: 100, height: 20))
        let hidden = tree.node("AXStaticText", value: "below" as CFString, frame: CGRect(x: 0, y: 500, width: 100, height: 20))
        let content = tree.node("AXGroup", frame: CGRect(x: 0, y: 0, width: 100, height: 1000), children: [visible, hidden])
        let scroll = tree.node("AXScrollArea", frame: CGRect(x: 0, y: 0, width: 100, height: 200), children: [content])
        let window = tree.node("AXWindow", title: "W", frame: CGRect(x: 0, y: 0, width: 100, height: 800), children: [scroll])
        let walker = walk(tree, root: window, clip: CGRect(x: 0, y: 0, width: 100, height: 800))
        let texts = walker.elements.filter { $0.role == "StaticText" }.compactMap { $0.value?.stringValue }
        XCTAssertEqual(texts, ["shown"], "the scroll area clips its content even though the window is taller")
    }

    func testListsContributeOnlyTheirVisibleRowsAndRowsLendTheirSelection() {
        let tree = FakeTree()
        var rows: [AXElement] = []
        for index in 0..<50 {
            let label = tree.node("AXStaticText", value: "file \(index)" as CFString, frame: CGRect(x: 0, y: Double(index * 20), width: 100, height: 20))
            rows.append(tree.node("AXRow", frame: CGRect(x: 0, y: Double(index * 20), width: 100, height: 20), children: [label],
                                  extra: ["AXSelected": index == 1 ? kCFBooleanTrue : kCFBooleanFalse]))
        }
        let list = tree.node("AXOutline", frame: CGRect(x: 0, y: 0, width: 100, height: 1000), children: rows)
        tree.setVisibleRows(list, Array(rows[0..<3]))
        let window = tree.node("AXWindow", title: "Files", frame: CGRect(x: 0, y: 0, width: 100, height: 1000), children: [list])
        let source = FakeSource(tree)
        let walker = walk(tree, root: window, clip: CGRect(x: 0, y: 0, width: 100, height: 1000), source: source)
        let labels = walker.elements.filter { $0.role == "StaticText" }
        XCTAssertEqual(labels.compactMap { $0.value?.stringValue }, ["file 0", "file 1", "file 2"])
        XCTAssertEqual(labels.map(\.selected), [false, true, false], "text in a row shows the row's selection")
        XCTAssertEqual(labels.map(\.actions), [[.click], [.click], [.click]], "a click on row text selects the row")
        XCTAssertEqual(source.rowBatches.map(\.count), [3], "the source is told which rows will be walked")
        XCTAssertEqual(walker.listRoles, 1)
    }

    func testWebTogglesAreNotOfferedSetValue() {
        let tree = FakeTree()
        let box = tree.node("AXCheckBox", title: "Subscribe", value: 0 as CFNumber, frame: CGRect(x: 0, y: 0, width: 20, height: 20),
                            actions: ["AXPress"], settable: ["AXValue"])
        let field = tree.node("AXTextField", title: "Email", value: "" as CFString, frame: CGRect(x: 0, y: 30, width: 200, height: 20),
                              settable: ["AXValue", "AXFocused"])
        let web = tree.node("AXWebArea", title: "Signup", frame: CGRect(x: 0, y: 0, width: 400, height: 400), children: [box, field])
        let window = tree.node("AXWindow", title: "Browser", frame: CGRect(x: 0, y: 0, width: 400, height: 400), children: [web])
        let walker = walk(tree, root: window, clip: CGRect(x: 0, y: 0, width: 400, height: 400))
        let checkbox = walker.elements.first { $0.role == "CheckBox" }!
        XCTAssertEqual(checkbox.actions, [.click])
        let email = walker.elements.first { $0.role == "TextField" }!
        XCTAssertEqual(email.actions, [.click, .typeText, .setValue])
        XCTAssertTrue(walker.webIDs.contains(email.id))
        XCTAssertFalse(walker.webIDs.contains(walker.elements[0].id), "the window itself is not web content")
    }

    func testTextLabelsWithAWritableValueAreNotEditors() {
        let tree = FakeTree()
        let label = tree.node("AXTextField", value: "Name" as CFString, frame: CGRect(x: 0, y: 0, width: 80, height: 20), settable: ["AXValue"])
        let window = tree.node("AXWindow", title: "W", frame: CGRect(x: 0, y: 0, width: 100, height: 100), children: [label])
        let walker = walk(tree, root: window, clip: CGRect(x: 0, y: 0, width: 100, height: 100))
        let field = walker.elements[1]
        XCTAssertEqual(field.actions, [.click], "a label claiming a writable value is not offered TYPE_TEXT or SET_VALUE")
        XCTAssertEqual(field.metadata["text_editable"], false)
    }

    func testRecordsSheetsAsModalRoots() {
        let tree = FakeTree()
        let cancel = tree.node("AXButton", title: "Cancel", frame: CGRect(x: 10, y: 10, width: 60, height: 20), actions: ["AXPress"])
        let sheet = tree.node("AXSheet", frame: CGRect(x: 0, y: 0, width: 200, height: 100), children: [cancel])
        let window = tree.node("AXWindow", title: "W", frame: CGRect(x: 0, y: 0, width: 400, height: 300), children: [sheet])
        let walker = walk(tree, root: window, clip: CGRect(x: 0, y: 0, width: 400, height: 300))
        XCTAssertEqual(walker.modalRoots.count, 1)
        XCTAssertFalse(walker.modalRoots[0].isRoot)
    }

    func testAStalledSourceKeepsWhatWasAlreadyRead() {
        let tree = FakeTree()
        var children: [AXElement] = []
        for index in 0..<20 {
            children.append(tree.node("AXButton", title: "B\(index)", frame: CGRect(x: 0, y: Double(index * 10), width: 50, height: 10), actions: ["AXPress"]))
        }
        let window = tree.node("AXWindow", title: "W", frame: CGRect(x: 0, y: 0, width: 100, height: 300), children: children)
        let source = FakeSource(tree, stallAfter: 12)
        let walker = walk(tree, root: window, clip: CGRect(x: 0, y: 0, width: 100, height: 300), source: source)
        XCTAssertTrue(walker.stoppedEarly)
        XCTAssertGreaterThan(walker.elements.count, 1)
        XCTAssertLessThan(walker.elements.count, 21)
        XCTAssertEqual(walker.elements.first?.role, "Window")
    }

    func testIdsStayStableAcrossWalksOfTheSameElements() {
        let tree = FakeTree()
        let a = tree.node("AXButton", title: "A", frame: CGRect(x: 0, y: 0, width: 50, height: 10), actions: ["AXPress"])
        let b = tree.node("AXButton", title: "B", frame: CGRect(x: 0, y: 20, width: 50, height: 10), actions: ["AXPress"])
        let window = tree.node("AXWindow", title: "W", frame: CGRect(x: 0, y: 0, width: 100, height: 100), children: [a, b])
        let identities = IdentityRegistry<AXElement>()
        func ids() -> [String: String] {
            identities.beginObservation()
            let walker = TreeWalker(source: FakeSource(tree), identities: identities)
            walker.walk(window, clip: Rect(x: 0, y: 0, width: 100, height: 100))
            return Dictionary(uniqueKeysWithValues: walker.elements.map { ($0.name, $0.id) })
        }
        let first = ids()
        tree.attributes[window]?["AXChildren"] = [b.raw] as CFArray
        let second = ids()
        XCTAssertEqual(second["B"], first["B"])
        XCTAssertNil(second["A"])
    }
}
