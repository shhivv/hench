import AppKit
import Foundation
import HostKit
import XCTest
@testable import MacData

/// Checks that refuse before anything is launched or opened; no app is touched.
final class AppLifecycleTests: XCTestCase {
    let apps = AppLifecycle()

    func testInstalledAppsResolveByNameBundleIDOrPath() throws {
        let byName = try AppLifecycle.installedApp("Calculator")
        XCTAssertEqual(byName.path, "/System/Applications/Calculator.app")
        XCTAssertEqual(try AppLifecycle.installedApp("com.apple.calculator").path, byName.path)
        XCTAssertEqual(try AppLifecycle.installedApp("/System/Applications/Calculator.app").path, byName.path)
        XCTAssertHostError(.notFound) { try AppLifecycle.installedApp("Third Hand No Such App") }
        XCTAssertHostError(.notFound) { try AppLifecycle.installedApp("/tmp") }
    }

    func testProtectedAppsAreRefusedBeforeLaunching() async {
        await assertHostError(.protectedTarget) { try await self.apps.launch(app: "com.apple.Terminal") }
        await assertHostError(.protectedTarget) { try await self.apps.quit(pid: getpid()) }
        await assertHostError(.protectedTarget) { try await self.apps.hide(pid: getpid()) }
        await assertHostError(.appNotRunning) { try await self.apps.quit(pid: 999_999) }
    }

    func testDocumentsMustBeFilesOutsideProtectedPlaces() async {
        await assertHostError(.invalidArguments) {
            try await self.apps.launch(app: "Calculator", documents: [URL(string: "https://example.com")!])
        }
        await assertHostError(.policyDenied) {
            try await self.apps.launch(app: "Calculator", documents: [URL(fileURLWithPath: PathResolver.home + "/Library/Keychains/login.keychain-db")])
        }
    }

    func testWaitingForAWindowTimesOutAndNoticesExit() async throws {
        let process = try Shell().spawnBackground(.argv(["/bin/sleep", "30"]))
        await assertHostError(.timeout) { try await self.apps.waitForWindow(pid: process.pid, timeout: .milliseconds(300)) }
        _ = try await Shell.terminate(pid: process.pid)
        await assertHostError(.appNotRunning) { try await self.apps.waitForWindow(pid: process.pid, timeout: .seconds(1)) }
    }

    func testURLsAreCheckedBeforeOpening() async {
        let opener = URLOpener()
        await assertHostError(.invalidArguments) { try await opener.open(URL(string: "example.com")!) }
        await assertHostError(.policyDenied) {
            try await opener.open(URL(fileURLWithPath: PathResolver.home + "/.ssh/id_rsa"))
        }
        await assertHostError(.protectedTarget) { try await opener.open(URL(string: "https://example.com")!, in: "com.apple.Terminal") }
        await assertHostError(.notFound) { try await opener.open(URL(string: "thirdhand-no-such-scheme-\(UUID().uuidString.prefix(6)):x")!) }
    }

    func testUndoExecutorCoverage() async {
        let handled: [LedgerEntry.Undo] = [
            .deleteFile(path: "/x"), .restoreFile(path: "/x", backup: "/y"), .moveFile(from: "/x", to: "/y"),
            .restoreDefault(domain: "d", key: "k", oldValue: nil), .restoreClipboard(archive: "/a"), .quitApp(pid: 1, bundleID: nil),
            .hideApp(pid: 1), .terminateProcess(pid: 1), .custom(kind: FileOps.removeEmptyDirectoryUndo, arguments: [:]),
            .custom(kind: AppLifecycle.unhideAppUndo, arguments: [:]),
        ]
        for undo in handled { XCTAssertTrue(DataUndo.handles(undo), "\(undo)") }
        XCTAssertFalse(DataUndo.handles(.closeWindow(pid: 1, windowID: nil, title: "")))
        XCTAssertFalse(DataUndo.handles(.custom(kind: URLOpener.closeURLUndo, arguments: [:])))
        await assertHostError(.unsupportedAction) { try await DataUndo().run(.minimizeWindow(pid: 1, windowID: 1)) }
    }
}
