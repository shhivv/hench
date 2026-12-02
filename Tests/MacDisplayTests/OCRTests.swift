import CoreGraphics
import HostKit
import XCTest
@testable import MacDisplay

/// A Vision-like line: boxes for parts of the text are proportional to character offsets.
struct FakeLine: TextObservation {
    var text: String
    var confidence: Double
    var boundingBox: CGRect

    func boundingBox(for range: Range<String.Index>) -> CGRect? {
        let count = Double(text.count)
        let start = Double(text.distance(from: text.startIndex, to: range.lowerBound)) / count
        let end = Double(text.distance(from: text.startIndex, to: range.upperBound)) / count
        return CGRect(x: boundingBox.minX + start * boundingBox.width, y: boundingBox.minY,
                      width: (end - start) * boundingBox.width, height: boundingBox.height)
    }
}

final class OCRIdentityTests: XCTestCase {
    /// Values computed by arc-cua's own `_ocr_id` and `_ocr_guard`.
    func testIdsAndGuardsMatchArc() {
        let cases: [(Rect, UInt32, String, String, String)] = [
            (Rect(x: 100, y: 200, width: 50, height: 16), 42, "(42, 10, 26, 6, 2)", "ocr_4e4d496f8338c5", "a730ab9bfbfb0eccdf29"),
            (Rect(x: 12.5, y: 7.5, width: 30, height: 12), 7, "(7, 2, 2, 4, 2)", "ocr_885ffe5cbc08b4", "ab50a6d9dddf2f22f7e4"),
            (Rect(x: -1512, y: 33.3, width: 120.4, height: 18), 123456, "(123456, -121, 5, 15, 2)", "ocr_013a1b3cb52666", "319f6d4dd448bea0143d"),
            (Rect(x: 1530, y: 60, width: 6, height: 4), 99, "(99, 128, 8, 1, 0)", "ocr_bfe2a3a311381d", "9b165b55817cea68fee1"),
        ]
        for (bounds, window, key, id, guardValue) in cases {
            XCTAssertEqual(OCRIdentity.key(bounds: bounds, windowID: window), key)
            XCTAssertEqual(OCRIdentity.id(bounds: bounds, windowID: window), id)
            XCTAssertEqual(OCRIdentity.semanticGuard(bounds: bounds, windowID: window), guardValue)
        }
    }

    func testRoundingIsPythons() {
        XCTAssertEqual([2.5, 3.5, -0.5, -1.5, 0.49999, 1.5].map(OCRIdentity.pyRound), [2, 4, 0, -2, 0, 2])
    }

    func testIdSurvivesSmallShiftsButNotMoves() {
        let base = Rect(x: 100, y: 200, width: 50, height: 16)
        let nudged = Rect(x: 100.5, y: 200.5, width: 50.5, height: 16)
        let moved = Rect(x: 100, y: 240, width: 50, height: 16)
        XCTAssertEqual(OCRIdentity.id(bounds: base, windowID: 1), OCRIdentity.id(bounds: nudged, windowID: 1))
        XCTAssertNotEqual(OCRIdentity.id(bounds: base, windowID: 1), OCRIdentity.id(bounds: moved, windowID: 1))
        XCTAssertNotEqual(OCRIdentity.id(bounds: base, windowID: 1), OCRIdentity.id(bounds: base, windowID: 2))
    }
}

final class OCRTextTests: XCTestCase {
    /// Values computed by arc-cua's `_normalize_ocr_text` and `_looks_like_text_input`.
    func testNormalizationAndTextInputMatchArc() {
        let cases: [(String, String, Bool)] = [
            ("Hello, World!", "hello world", false),
            ("  Straße  ÉCOLE\tx ", "strasse école x", false),
            ("What doyou want to plafP", "what doyou want to plafp", true),
            ("Search…", "search", true),
            ("Enter   name:", "enter name", true),
            ("N° 42½", "n 42½", false),
        ]
        for (text, normalized, input) in cases {
            XCTAssertEqual(OCRText.normalized(text), normalized, text)
            XCTAssertEqual(OCRText.looksLikeTextInput(text), input, text)
        }
    }

    func testPositionMatchesArc() {
        XCTAssertEqual(OCRText.position(centerX: 0.1, centerY: 0.1), "top left")
        XCTAssertEqual(OCRText.position(centerX: 0.5, centerY: 0.5), "middle center")
        XCTAssertEqual(OCRText.position(centerX: 0.9, centerY: 0.95), "bottom right")
        XCTAssertEqual(OCRText.position(centerX: 0.34, centerY: 0.66), "middle center")
    }

    func testDisplayNameCollapsesWhitespaceAndCutsAt240() {
        XCTAssertEqual(OCRText.displayName("  a \t b\n\nc  "), "a b c")
        XCTAssertEqual(OCRText.displayName(String(repeating: "x", count: 300)).count, 240)
    }

    func testMappingPointsBackIntoTheRawText() {
        let raw = "Save, As…  Copy"
        let (normalized, sources) = OCRText.mapped(raw)
        XCTAssertEqual(normalized, "save as copy")
        XCTAssertEqual(sources.count, normalized.count)
        let found = normalized.range(of: "as copy")!
        let start = normalized.distance(from: normalized.startIndex, to: found.lowerBound)
        let end = normalized.distance(from: normalized.startIndex, to: found.upperBound)
        XCTAssertEqual(String(raw[sources[start].lowerBound..<sources[end - 1].upperBound]), "As…  Copy")
    }
}

final class OCRBuilderTests: XCTestCase {
    let window = Rect(x: 100, y: 50, width: 800, height: 600)

    func result(_ lines: [FakeLine], options: OCROptions = OCROptions()) -> OCRResult {
        OCR.result(from: lines, windowID: 77, windowBounds: window, imageWidth: 1600, imageHeight: 1200, options: options)
    }

    func testLinesBecomeElementsInGlobalPoints() {
        // Vision: bottom-left origin, normalized. This box is the window's top-left quarter by quarter.
        let line = FakeLine(text: "  Hello   world ", confidence: 0.91234, boundingBox: CGRect(x: 0, y: 0.75, width: 0.25, height: 0.25))
        let element = result([line]).elements[0]
        XCTAssertEqual(element.bounds, Rect(x: 100, y: 50, width: 200, height: 150))
        XCTAssertEqual(element.name, "Hello world")
        XCTAssertEqual(element.role, "visible_text")
        XCTAssertEqual(element.source, "ocr")
        XCTAssertEqual(element.actions, [.click, .doubleClick, .rightClick])
        XCTAssertEqual(element.metadata["confidence"], .number(0.912))
        XCTAssertEqual(element.metadata["window_id"], .number(77))
        XCTAssertEqual(element.metadata["position"], .string("top left"))
        XCTAssertEqual(element.id, OCRIdentity.id(bounds: element.bounds!, windowID: 77))
        XCTAssertEqual(element.metadata["guard"], .string(OCRIdentity.semanticGuard(bounds: element.bounds!, windowID: 77)))
        XCTAssertTrue(element.id.hasPrefix("ocr_"))
    }

    func testDropsLowConfidenceEmptyAndBoxlessReadings() {
        let lines = [
            FakeLine(text: "kept", confidence: 0.45, boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05)),
            FakeLine(text: "faint", confidence: 0.44, boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.05)),
            FakeLine(text: "   ", confidence: 0.99, boundingBox: CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.05)),
            FakeLine(text: "flat", confidence: 0.99, boundingBox: CGRect(x: 0.1, y: 0.4, width: 0.2, height: 0)),
            FakeLine(text: "nan", confidence: .nan, boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.05)),
        ]
        XCTAssertEqual(result(lines).elements.map(\.name), ["kept"])
    }

    func testStopsAtMaxElements() {
        let lines = (0..<10).map { FakeLine(text: "line \($0)", confidence: 0.9, boundingBox: CGRect(x: 0.1, y: Double($0) / 10, width: 0.3, height: 0.05)) }
        XCTAssertEqual(result(lines, options: OCROptions(maxElements: 4)).elements.map(\.name), ["line 0", "line 1", "line 2", "line 3"])
    }

    func testIdsStayWhenSpellingChanges() {
        let box = CGRect(x: 0.2, y: 0.5, width: 0.2, height: 0.04)
        let first = result([FakeLine(text: "Settings", confidence: 0.9, boundingBox: box)]).elements[0]
        let second = result([FakeLine(text: "Setings", confidence: 0.6, boundingBox: box.offsetBy(dx: 0.001, dy: 0))]).elements[0]
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(first.metadata["guard"], second.metadata["guard"])
    }

    func testCollidingIdsGetASuffix() {
        let box = CGRect(x: 0.2, y: 0.5, width: 0.2, height: 0.04)
        let ids = result([FakeLine(text: "a", confidence: 0.9, boundingBox: box), FakeLine(text: "b", confidence: 0.9, boundingBox: box)]).elements.map(\.id)
        XCTAssertEqual(ids[1], ids[0] + "_2")
    }

    func testPlaceholderTextOffersTyping() {
        let element = result([FakeLine(text: "Search mail", confidence: 0.9, boundingBox: CGRect(x: 0.1, y: 0.8, width: 0.3, height: 0.05))]).elements[0]
        XCTAssertEqual(element.actions.last, .typeText)
    }
}

final class OCRFindTests: XCTestCase {
    let window = Rect(x: 0, y: 0, width: 1000, height: 500)

    func testVisionReadsARenderedLineIntoGlobalPoints() throws {
        // Real Vision on a rendered image (no app or permission needed), as if it were a 120x24 pt window at 2x.
        let image = try XCTUnwrap(OCR.sampleLine())
        let window = Rect(x: -500, y: 300, width: 120, height: 24)
        let result = try OCR.recognize(image, windowID: 5, windowBounds: window)
        let match = try XCTUnwrap(OCR.find("third hand", in: result).first, "Read: \(result.elements.map(\.name))")
        XCTAssertEqual(match.matched, "Third Hand")
        XCTAssertTrue(window.contains(match.bounds.center))
        XCTAssertLessThan(match.bounds.width, match.lineBounds.width)
        XCTAssertEqual(result.elements.first?.source, "ocr")
    }

    func testFindsAWordInsideALineAndPlacesIt() {
        // "Open Recent File" across the whole width of the window, at the top.
        let line = FakeLine(text: "Open Recent File", confidence: 0.8, boundingBox: CGRect(x: 0, y: 0.875, width: 1, height: 0.125))
        let found = OCR.find("recent", in: OCR.result(from: [line], windowID: 1, windowBounds: window, imageWidth: 1000, imageHeight: 500))
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].matched, "Recent")
        XCTAssertFalse(found[0].exact)
        XCTAssertEqual(found[0].lineBounds, Rect(x: 0, y: 0, width: 1000, height: 62.5))
        XCTAssertEqual(found[0].bounds.x, 5.0 / 16 * 1000, accuracy: 0.001)
        XCTAssertEqual(found[0].bounds.width, 6.0 / 16 * 1000, accuracy: 0.001)
        XCTAssertEqual(found[0].bounds.y, 0, accuracy: 0.001)
    }

    func testIgnoresCaseAndPunctuationAndRanksWholeLinesFirst() {
        let lines = [
            FakeLine(text: "Save as template…", confidence: 0.99, boundingBox: CGRect(x: 0, y: 0.8, width: 0.5, height: 0.1)),
            FakeLine(text: "SAVE AS", confidence: 0.7, boundingBox: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.1)),
            FakeLine(text: "Cancel", confidence: 0.9, boundingBox: CGRect(x: 0, y: 0.2, width: 0.5, height: 0.1)),
        ]
        let found = OCR.find("save-as", in: OCR.result(from: lines, windowID: 1, windowBounds: window, imageWidth: 1000, imageHeight: 500))
        XCTAssertEqual(found.map(\.line), ["SAVE AS", "Save as template…"])
        XCTAssertEqual(found.map(\.exact), [true, false])
        XCTAssertEqual(found[1].matched, "Save as")
    }

    func testEmptyQueryFindsNothing() {
        let line = FakeLine(text: "x", confidence: 0.9, boundingBox: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertTrue(OCR.find(" … ", in: OCR.result(from: [line], windowID: 1, windowBounds: window, imageWidth: 10, imageHeight: 10)).isEmpty)
    }
}

final class OCRMergeTests: XCTestCase {
    func ax(_ name: String, _ bounds: Rect, actions: [ActionKind] = [.click], value: String? = nil) -> Element {
        Element(id: "ax_\(name)", role: "AXButton", name: name, value: value.map(JSONValue.string), actions: actions, bounds: bounds, source: "ax")
    }

    func ocr(_ text: String, _ bounds: Rect, confidence: Double = 0.9) -> Element {
        Element(id: "ocr_\(text)", role: "visible_text", name: text, actions: [.click], bounds: bounds, source: "ocr",
                metadata: ["confidence": .number(confidence)])
    }

    // arc-cua's tests/test_ocr_dedupe.py, case for case.
    func testOCRReadingOfAnActionableControlIsDropped() {
        let tab = ax("Normal | Applied research", Rect(x: 0, y: 0, width: 200, height: 30))
        XCTAssertTrue(OCRMerge.dropSeenByAccessibility([ocr("Norm", Rect(x: 10, y: 5, width: 40, height: 20))], accessibility: [tab]).isEmpty)
    }

    func testOCRTextIsKeptWhenAccessibilityCannotActOnItOrDoesNotContainIt() {
        let label = ocr("Save", Rect(x: 10, y: 5, width: 40, height: 20))
        let others = [
            ax("Save", Rect(x: 0, y: 0, width: 200, height: 30), actions: []),
            ax("Save", Rect(x: 300, y: 0, width: 200, height: 30)),
            ax("Cancel", Rect(x: 0, y: 0, width: 200, height: 30)),
        ]
        XCTAssertEqual(OCRMerge.dropSeenByAccessibility([label], accessibility: others), [label])
        let short = ocr("OK", Rect(x: 10, y: 5, width: 20, height: 20))
        XCTAssertEqual(OCRMerge.dropSeenByAccessibility([short], accessibility: [ax("OK", Rect(x: 0, y: 0, width: 200, height: 30))]), [short])
    }

    func testValueMatchesOnlyWhenTheOCRTextCoversMostOfIt() {
        let field = ax("", Rect(x: 0, y: 0, width: 300, height: 30), value: "Get Lucky Daft Punk")
        XCTAssertTrue(OCRMerge.dropSeenByAccessibility([ocr("Get Lucky Daft Punk", Rect(x: 10, y: 5, width: 150, height: 20))], accessibility: [field]).isEmpty)
        let terminal = ax("", Rect(x: 0, y: 0, width: 800, height: 600), value: "$ ls\nREADME.md\nsrc\ntests\n$ git status\nOn branch master")
        let line = ocr("README.md", Rect(x: 10, y: 20, width: 80, height: 16))
        XCTAssertEqual(OCRMerge.dropSeenByAccessibility([line], accessibility: [terminal]), [line])
    }

    func testDedupeKeepsTheMostConfidentOfOverlappingReadings() {
        let weak = ocr("Sav", Rect(x: 10, y: 10, width: 40, height: 20), confidence: 0.5)
        let strong = ocr("Save", Rect(x: 11, y: 10, width: 40, height: 20), confidence: 0.95)
        let apart = ocr("Open", Rect(x: 200, y: 10, width: 40, height: 20), confidence: 0.7)
        XCTAssertEqual(OCRMerge.dedupe([weak, apart, strong]).map(\.name), ["Save", "Open"])
        XCTAssertEqual(OCRMerge.iou(Rect(x: 0, y: 0, width: 10, height: 10), Rect(x: 5, y: 0, width: 10, height: 10)), 50.0 / 150, accuracy: 1e-9)
    }
}
