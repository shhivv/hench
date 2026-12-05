import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// run_code: JavaScript with helpers for numbers and tables, given data and files Hench reads for it.
final class ComputeTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("hench-compute-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func run(_ code: String, data: JSONValue? = nil, files: [String: String] = [:]) -> Compute.Outcome {
        Compute.evaluate(Compute.Job(code: code, data: data, files: files))
    }

    private func operation(_ args: [String: JSONValue]) async throws -> JSONValue {
        let registry = OperationRegistry()
        CodeOperation.register(registry, runner: .here)
        let operation = try XCTUnwrap(registry.operation(named: CodeOperation.name))
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil }, approvals: nil, approvalTimeout: 5)
        return try await operation.handler(Arguments(args), context).structured
    }

    func testTheAnswerIsWhatItReturnsOrItsLastExpression() {
        XCTAssertEqual(run("return sum([1, 2, 3.5])").result, 6.5)
        XCTAssertEqual(run("const xs = [3, 1, 2]\nmedian(xs)").result, 2, "no return: the last expression")
        XCTAssertEqual(run("return { total: 10, by: new Map([['a', 1]]), seen: new Set([1, 2]) }").result,
                       ["total": 10, "by": ["a": 1], "seen": [1, 2]])
        XCTAssertEqual(run("return 1 / 0").result, "Infinity")
        XCTAssertEqual(run("let x = 1").result, .null)
    }

    func testHelpersForNumbersAndLists() {
        let rows = "[{c:'food',v:12},{c:'rent',v:1000},{c:'food',v:8},{c:'fun',v:'$40.50'}]"
        XCTAssertEqual(run("return sumBy(\(rows), 'c', 'v')").result, ["food": 20, "rent": 1000, "fun": 40.5])
        XCTAssertEqual(run("return mean(\(rows), 'v')").result, 265.125)
        XCTAssertEqual(run("return percentile([1,2,3,4,5], 90)").result, 4.6)
        XCTAssertEqual(run("return round(stdev([2,4,4,4,5,5,7,9]), 3)").result, 2.138)
        XCTAssertEqual(run("return sortBy(\(rows), 'v', true).map(r => r.c)").result, ["rent", "fun", "food", "food"])
        XCTAssertEqual(run("return countBy(\(rows), r => r.c)").result, ["food": 2, "rent": 1, "fun": 1])
        XCTAssertEqual(run("return money(1234.5)").result, "$1,234.50")
        XCTAssertEqual(run("return days('2026-12-01', '2026-12-25')").result, 24)
    }

    func testWhatItPrintsAndWhereItFailedComeBack() {
        let printed = run("print('total', 3); console.log({a: 1}); return 1")
        XCTAssertEqual(printed.printed, ["total 3", #"{"a":1}"#])
        let failed = run("const x = 1\nconst y = null\nreturn y.z")
        XCTAssertNil(failed.result)
        XCTAssertEqual(failed.error, "TypeError: null is not an object (evaluating 'y.z') (line 3)", "the line in their code")
        XCTAssertNotNil(run("return (").error, "a syntax error")
        let flood = run("for (let i = 0; i < 500; i++) print(i)")
        XCTAssertEqual(flood.printed.count, Compute.printLimit + 1, "printing stops, and says so")
        let big = run("return 'x'.repeat(30000)")
        XCTAssertTrue(big.cut)
    }

    func testCSVFilesArriveAsRowsWithNumbersAsNumbers() {
        let csv = "Date,Item,Amount\n2026-12-01,\"Coffee, large\",$4.50\n2026-12-02,Rent,\"1,200\"\n2026-12-03,Refund,(30)\n"
        let outcome = run("return { rows: tables['spend.csv'].length, total: sum(tables['spend.csv'], 'Amount'), item: tables['spend.csv'][0].Item, date: tables['spend.csv'][0].Date }",
                          files: ["spend.csv": csv])
        XCTAssertEqual(outcome.result, ["rows": 3, "total": 1174.5, "item": "Coffee, large", "date": "2026-12-01"])
        XCTAssertEqual(run("return parseCSV('a\\tb\\n1\\t2')").result, [["a": 1, "b": 2]], "tabs are found")
        XCTAssertEqual(run("return json['x.json'].n + data.k", data: ["k": 2], files: ["x.json": #"{"n": 40}"#]).result, 42)
        XCTAssertTrue(run("return table([{a: 1, b: 'two'}])").result?.stringValue?.contains("a  b") == true)
    }

    func testTheOperationReadsTextFilesAndRefusesSpreadsheetsThatArent() async throws {
        let path = folder.appendingPathComponent("budget.csv")
        try "category,amount\nfood,10\nfood,5\nrent,100\n".write(to: path, atomically: true, encoding: .utf8)
        let result = try await operation(["code": "return sumBy(tables['budget.csv'], 'category', 'amount')", "files": [.string(path.path)]])
        XCTAssertEqual(result["result"], ["food": 15, "rent": 100])

        let printed = try await operation(["code": "print('working'); return data.n * 2", "data": ["n": 21]])
        XCTAssertEqual(printed["result"], 42)
        XCTAssertEqual(printed["printed"], "working")

        let failed = try await operation(["code": "return nope()"])
        XCTAssertEqual(failed["error"]?.stringValue?.hasPrefix("ReferenceError"), true, "a failure is an answer the planner can fix")

        for (name, code) in [("sheet.xlsx", HostError.Code.invalidArguments), ("missing.csv", .notFound)] {
            if name.hasSuffix("xlsx") { try Data([0x50, 0x4b, 0x03, 0x04]).write(to: folder.appendingPathComponent(name)) }
            do {
                _ = try await operation(["code": "return 1", "files": [.string(folder.appendingPathComponent(name).path)]])
                XCTFail("\(name) was read")
            } catch let error as HostError {
                XCTAssertEqual(error.code, code, name)
            }
        }
    }

    func testThePlannerHasItAndTheStepSaysWhatItWorksOn() {
        XCTAssertTrue(PlannerConfiguration.allowedTools.contains(CodeOperation.name))
        var describer = StepDescriber()
        let step = describer.describe(tool: "mcp__hench__run_code", input: ["code": "return 1", "files": ["/Users/sam/Documents/budget.csv"]])
        XCTAssertEqual(step.title, "Working out the numbers")
        XCTAssertEqual(step.detail, "budget.csv")
        _ = describer
    }
}
