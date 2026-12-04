import XCTest
@testable import Hench

/// Hench leaves the first request to macOS's own prompt, and opens System Settings once macOS won't prompt again.
final class PermissionAskingTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "hench.test.permissions-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testFirstMacOSPromptsThenSystemSettings() {
        let asking = PermissionAsking(defaults: defaults, signature: "identifier com.getaero.app and certificate leaf = H\"A\"")
        XCTAssertEqual(asking.next(.screenRecording), .macOSPrompts)
        asking.asked(.screenRecording)
        XCTAssertEqual(asking.next(.screenRecording), .openSettings)
        XCTAssertEqual(asking.next(.accessibility), .macOSPrompts, "each permission is asked for on its own")
    }

    func testACopySignedDifferentlyIsAskedForAgain() {
        PermissionAsking(defaults: defaults, signature: "certificate A").asked(.accessibility)
        XCTAssertEqual(PermissionAsking(defaults: defaults, signature: "certificate A").next(.accessibility), .openSettings)
        XCTAssertEqual(PermissionAsking(defaults: defaults, signature: "certificate B").next(.accessibility), .macOSPrompts)
    }

    func testTheKeysAreTheOnesErasingKeeps() {
        XCTAssertEqual(Set(PermissionAsking.keys), ["AskedMacOSForAccessibility", "AskedMacOSForScreenRecording"])
        XCTAssertFalse(PermissionAsking.currentSignature.isEmpty, "the test runner is signed, if only ad hoc")
    }
}
