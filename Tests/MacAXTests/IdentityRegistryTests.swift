import XCTest
@testable import MacAX

final class IdentityRegistryTests: XCTestCase {
    func testIdsAreStableWhileElementsKeepAppearing() {
        let registry = IdentityRegistry<String>()
        registry.beginObservation()
        let first = ["button", "field", "list"].map(registry.id(for:))
        XCTAssertEqual(first, ["ax_1", "ax_2", "ax_3"])
        registry.beginObservation()
        XCTAssertEqual(["list", "button", "field"].map(registry.id(for:)), ["ax_3", "ax_1", "ax_2"])
    }

    func testAnElementMissingFromOneObservationLosesItsId() {
        let registry = IdentityRegistry<String>()
        registry.beginObservation()
        _ = registry.id(for: "sheet")
        _ = registry.id(for: "button")
        registry.beginObservation()
        _ = registry.id(for: "button")  // The sheet is gone this time.
        registry.beginObservation()
        XCTAssertEqual(registry.id(for: "button"), "ax_2")
        XCTAssertEqual(registry.id(for: "sheet"), "ax_3", "a returning element is a new element; ids are never reused")
    }

    func testIdsSurviveExactlyOneObservationWithoutTheElement() {
        // Ids seen in observation N are kept through the start of N+1, so freshness checks between observations
        // still find them.
        let registry = IdentityRegistry<Int>()
        registry.beginObservation()
        _ = registry.id(for: 7)
        registry.beginObservation()
        XCTAssertEqual(registry.existing(7), "ax_1")
    }

    func testAPartialObservationForgetsNothing() {
        let registry = IdentityRegistry<String>()
        registry.beginObservation()
        _ = ["a", "b", "c"].map(registry.id(for:))
        registry.beginObservation()
        _ = registry.id(for: "a")  // The app stopped answering here.
        registry.keepAll()
        registry.beginObservation()
        XCTAssertEqual(registry.existing("c"), "ax_3", "an element a partial read did not reach keeps its id")
        XCTAssertEqual(registry.id(for: "c"), "ax_3")
    }

    func testAccessibilityElementsAreKeyedByIdentityNotWrapper() {
        let registry = IdentityRegistry<AXElementKey>()
        registry.beginObservation()
        let id = registry.id(for: AXElementKey(pid: 4242))
        XCTAssertEqual(registry.id(for: AXElementKey(pid: 4242)), id, "two wrappers of one remote element share an id")
        XCTAssertNotEqual(registry.id(for: AXElementKey(pid: 4243)), id)
    }
}

import MacSystem

/// A fresh wrapper per call, so the test proves equality is by the remote object.
struct AXElementKey: Hashable {
    let element: AXElement
    init(pid: pid_t) { element = AXElement.application(pid) }
}
