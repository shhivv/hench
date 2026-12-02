import Foundation
import HostKit
import XCTest
@testable import MacScripting

/// Shortcuts against a stand-in for /usr/bin/shortcuts, so no real shortcut is ever run.
final class ShortcutsTests: XCTestCase {
    var folder: URL!
    var ledger: RecordingLedger!
    var shortcuts: Shortcuts!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-fake-shortcuts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tool = folder.appendingPathComponent("shortcuts")
        try Data(Self.fakeTool.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        ledger = RecordingLedger()
        shortcuts = Shortcuts(executable: tool, ledger: ledger)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testSplitNamesAndIdentifiers() {
        let id = "0B6A3D1E-7C2F-4B0A-9E55-1F2A3B4C5D6E"
        XCTAssertEqual(Shortcuts.split("Resize (big) (\(id))").name, "Resize (big)")
        XCTAssertEqual(Shortcuts.split("Resize (big) (\(id))").identifier, id)
        XCTAssertEqual(Shortcuts.split("Plain name").identifier, nil)
        XCTAssertEqual(Shortcuts.split("Ends (not a uuid)").name, "Ends (not a uuid)")
    }

    func testRunArgumentsKeepTheNameAfterTheTerminator() {
        let name = "--output-path /etc/passwd"
        let arguments = Shortcuts.runArguments(name: name, inputPaths: ["/tmp/in"], outputPath: "/tmp/out", outputType: "public.plain-text")
        XCTAssertEqual(arguments, ["run", "--input-path", "/tmp/in", "--output-path", "/tmp/out", "--output-type", "public.plain-text", "--", name])
    }

    func testListWithFolders() async throws {
        let list = try await shortcuts.list()
        XCTAssertEqual(list.map(\.name), ["Make GIF", "Resize (big)", "Loose"])
        XCTAssertEqual(list.map(\.folder), ["Media", "Media", nil])
        XCTAssertEqual(list[0].identifier, "11111111-1111-1111-1111-111111111111")
        let folders = try await shortcuts.folders()
        XCTAssertEqual(folders, [ShortcutFolder(name: "Media", identifier: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")])
        XCTAssertTrue(ledger.entries.isEmpty, "listing changes nothing")
    }

    func testRunWithTextAndJSON() async throws {
        let text = "hello \"world\" $(rm -rf /) `x`\nline 2"
        let echoed = try await shortcuts.run(name: "Echo", input: .text(text), outputType: "public.plain-text")
        XCTAssertEqual(echoed.output, .string(text))
        let json = try await shortcuts.run(name: "Echo", input: .json(["a": [1, true]]), outputType: "public.json")
        XCTAssertEqual(json.output, ["a": [1, true]])
        let nothing = try await shortcuts.run(name: "Silent")
        XCTAssertEqual(nothing.output, .null)

        XCTAssertEqual(ledger.entries.count, 3)
        XCTAssertEqual(ledger.entries.map(\.kind), [.shortcutRun, .shortcutRun, .shortcutRun])
        XCTAssertTrue(ledger.entries.allSatisfy { $0.undo == nil && !$0.cleanupByDefault })
        XCTAssertEqual(ledger.entries[0].subject["name"], "Echo")
        XCTAssertEqual(ledger.entries[0].subject["outcome"], "succeeded")
        XCTAssertEqual(ledger.entries[0].subject["input"], "text")
        XCTAssertNil(ledger.entries[0].subject["input_text"], "the input itself is not recorded")
    }

    func testBinaryOutputIsLeftInAFile() async throws {
        let result = try await shortcuts.run(name: "Binary", outputType: "public.png")
        let path = try XCTUnwrap(result.output["path"]?.stringValue)
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).deletingLastPathComponent()) }
        XCTAssertEqual(result.output["type"], "public.png")
        XCTAssertEqual(result.output["bytes"], 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testErrors() async throws {
        do { _ = try await shortcuts.run(name: "Missing"); XCTFail("expected not_found") } catch let error as HostError {
            XCTAssertEqual(error.code, .notFound)
        }
        do { _ = try await shortcuts.run(name: "Broken"); XCTFail("expected script_error") } catch let error as HostError {
            XCTAssertEqual(error.code, .scriptError)
            XCTAssertEqual(error.message, "Error: the shortcut failed")
        }
        XCTAssertEqual(ledger.entries.map { $0.subject["outcome"] }, ["failed", "failed"], "failed runs are recorded too")
        for bad in [("", nil as String?), ("x", "not.a.type")] {
            do { _ = try await shortcuts.run(name: bad.0, outputType: bad.1); XCTFail("expected invalid_arguments") } catch let error as HostError {
                XCTAssertEqual(error.code, .invalidArguments)
            }
        }
        do { _ = try await shortcuts.run(name: "Echo", input: .files([URL(fileURLWithPath: "/nonexistent/thirdhand")])); XCTFail() } catch let error as HostError {
            XCTAssertEqual(error.code, .notFound)
        }
        XCTAssertEqual(ledger.entries.count, 2, "runs refused before starting are not recorded")
    }

    func testTimeoutAndCancellationStopTheTool() async throws {
        let start = Date()
        do { _ = try await shortcuts.run(name: "Slow", timeout: 0.5); XCTFail("expected a timeout") } catch let error as HostError {
            XCTAssertEqual(error.code, .timeout)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(ledger.entries.last?.subject["outcome"], "timed_out")

        let task = Task { try await self.shortcuts.run(name: "Slow", timeout: 30) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("expected cancellation") } catch let error as HostError {
            XCTAssertEqual(error.code, .cancelled)
        }
        XCTAssertEqual(ledger.entries.last?.subject["outcome"], "cancelled")
    }

    /// Answers like /usr/bin/shortcuts for a library of three shortcuts in one folder.
    static let fakeTool = #"""
    #!/bin/sh
    if [ "$1" = "list" ]; then
      case "$*" in
        *--folders*) echo "Media (AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA)" ;;
        *--folder-name*) echo "Make GIF (11111111-1111-1111-1111-111111111111)"; echo "Resize (big) (22222222-2222-2222-2222-222222222222)" ;;
        *) echo "Make GIF (11111111-1111-1111-1111-111111111111)"; echo "Resize (big) (22222222-2222-2222-2222-222222222222)"; echo "Loose (33333333-3333-3333-3333-333333333333)" ;;
      esac
      exit 0
    fi
    shift
    input=""; output=""; name=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --input-path) input="$2"; shift 2 ;;
        --output-path) output="$2"; shift 2 ;;
        --output-type) shift 2 ;;
        --) name="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    case "$name" in
      Echo) cat "$input" > "$output" ;;
      Silent) ;;
      Binary) printf '\211PNG' > "$output" ;;
      Slow) exec sleep 30 ;;
      Missing) echo "Error: The operation couldn’t be completed. Couldn’t find shortcut" >&2; exit 1 ;;
      *) echo "Error: the shortcut failed" >&2; exit 1 ;;
    esac
    """#
}

/// Keeps what is recorded, for assertions.
final class RecordingLedger: LedgerRecorder, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [LedgerEntry] = []
    var entries: [LedgerEntry] { lock.withLock { recorded } }
    func record(_ entry: LedgerEntry) { lock.withLock { recorded.append(entry) } }
}
