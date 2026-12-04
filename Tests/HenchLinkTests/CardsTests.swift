import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

final class CardsTests: XCTestCase {
    static let flight: JSONValue = [
        "kind": "flight", "number": "BA 117", "airline": "British Airways", "date": "Fri 5 Dec", "status": "On Time",
        "from": ["code": "lhr", "city": "London", "time": "9:40 AM", "terminal": "5", "gate": "B32"],
        "to": ["code": "JFK", "city": "New York", "time": "12:35 PM", "terminal": "7"],
        "duration": "7h 55m", "seat": "23A", "made_up": "dropped",
    ]

    func testAFlightCardIsTidiedToWhatThePhoneDraws() throws {
        let card = try LinkCard.make(Self.flight)
        XCTAssertEqual(card["from"]?["code"]?.stringValue, "LHR", "codes in capitals")
        XCTAssertEqual(card["status"]?.stringValue, "on time")
        XCTAssertNil(card["made_up"], "only the fields the phone knows")
        XCTAssertEqual(LinkCard.summary(card),
                       "British Airways BA 117 London (LHR) → New York (JFK). Fri 5 Dec, departs 9:40 AM, arrives 12:35 PM. On time.")
    }

    func testAFlightFromASearchNeedsOnlyItsAirline() throws {
        let option = try LinkCard.make(["kind": "flight", "airline": "Delta", "date": "Sat 5 Dec", "duration": "20h 57m",
                                        "from": ["code": "SYD", "city": "Sydney", "time": "10:40 AM"],
                                        "to": ["code": "JFK", "city": "New York", "time": "3:37 PM"],
                                        "stops": "1 stop · Los Angeles", "price": "₹1,16,762", "note": "Fastest"])
        XCTAssertNil(option["number"])
        XCTAssertEqual(option["price"]?.stringValue, "₹1,16,762")
        XCTAssertEqual(LinkCard.summary(option),
                       "Delta Sydney (SYD) → New York (JFK). Sat 5 Dec, departs 10:40 AM, arrives 3:37 PM. 1 stop · Los Angeles. ₹1,16,762.")
    }

    func testACardWithoutWhatItNeedsIsRefused() {
        XCTAssertThrowsError(try LinkCard.make(["kind": "flight", "from": ["code": "LHR"], "to": ["code": "JFK"]]), "no number or airline")
        XCTAssertThrowsError(try LinkCard.make(["kind": "flight", "number": "BA 117", "from": ["code": "LHR"]]), "nowhere to land")
        XCTAssertThrowsError(try LinkCard.make(["kind": "recipe", "title": "Soup"]), "a kind the phone can't draw")
    }

    func testWeatherPlaceAndEventCards() throws {
        let weather = try LinkCard.make(["kind": "weather", "place": "London", "now": 18, "condition": "Partly cloudy", "high": "19°", "low": "11°",
                                         "hourly": [["time": "3 PM", "temp": "19°", "condition": "Sunny"], ["time": "4 PM"]]])
        XCTAssertEqual(weather["now"]?.stringValue, "18", "a number becomes text")
        XCTAssertEqual(weather["hourly"]?.arrayValue?.count, 1, "an hour without a temperature is left out")
        XCTAssertEqual(LinkCard.summary(weather), "London: 18, partly cloudy. High 19°, low 11°.")
        let tomorrow = try LinkCard.make(["kind": "weather", "place": "Chennai", "day": "Tomorrow", "condition": "Mostly Cloudy",
                                          "high": "30°", "low": "23°"])
        XCTAssertNil(tomorrow["now"], "a forecast has no now")
        XCTAssertEqual(LinkCard.summary(tomorrow), "Chennai, tomorrow: mostly cloudy. High 30°, low 23°.")
        XCTAssertThrowsError(try LinkCard.make(["kind": "weather", "place": "Chennai", "condition": "Sunny"]), "neither now nor a forecast")

        let place = try LinkCard.make(["kind": "place", "name": "Dishoom", "rating": 4.63, "price": "$$", "hours": "Open until 11 PM",
                                       "url": "javascript:alert(1)", "maps_url": "https://maps.apple.com/?q=Dishoom"])
        XCTAssertEqual(place["rating"]?.doubleValue, 4.6)
        XCTAssertNil(place["url"], "only web and map links")
        XCTAssertEqual(place["maps_url"]?.stringValue, "https://maps.apple.com/?q=Dishoom")
        XCTAssertEqual(LinkCard.summary(place), "Dishoom. 4.6★, $$, Open until 11 PM")

        let event = try LinkCard.make(["kind": "event", "title": "Dinner with Sam", "date": "Sat 6 Dec", "time": "7:30 PM", "location": "Dishoom"])
        XCTAssertEqual(LinkCard.summary(event), "Dinner with Sam: Sat 6 Dec, 7:30 PM, at Dishoom.")
    }

    func testShowCardPutsTheCardInTheConversationNotAStep() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-cards-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false,
                                             startKillSwitch: false, persistTasks: false), screen: TestScreen(locked: false))
        let harness = ScriptedHarness()
        harness.then(.init(updates: [
            .toolStarted(id: "c1", name: "mcp__hench__show_card", input: Self.flight),
            .toolFinished(id: "c1", output: #"{"shown":true}"#, isError: false),
            .textEnded(id: "t1", text: "On time. Leave by 7 to make it."),
        ]))
        let link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                                   version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")))
        await link.start()
        let phone = PairedDevice(id: "icloud:phone-1", name: "iPhone", model: "", os: "", appVersion: "", tokenHash: "", pairedAt: 0, lastSeenAt: 0)
        _ = try await link.handleCloud("message.send", ["type": "message.send", "text": "Is my flight on time?"], device: phone)
        let deadline = Date().addingTimeInterval(5)
        var events: [LinkEvent] = []
        while Date() < deadline {
            events = await link.allThreads().first { $0.isMain }?.events ?? []
            if events.contains(where: { $0.kind == "task" && $0.status == "done" }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let card = try XCTUnwrap(events.first { $0.kind == "card" })
        XCTAssertEqual(card.card?["number"]?.stringValue, "BA 117")
        XCTAssertTrue(card.text?.hasPrefix("British Airways BA 117") == true, "said in words too")
        XCTAssertFalse(events.contains { $0.kind == "step" }, "showing a card isn't work to show")
        XCTAssertLessThan(events.firstIndex { $0.kind == "card" }!, events.firstIndex { $0.kind == "assistant" }!, "the card, then the reply")
        await link.stop()
    }
}
