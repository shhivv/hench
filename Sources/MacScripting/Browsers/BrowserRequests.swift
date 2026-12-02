import Foundation
import HostKit

/// The Apple Events BrowserTabs sends, built from each browser's four-char codes. No value is ever part of
/// script text: URLs travel as text descriptors.
enum BrowserRequests {
    static func everyWindow() -> ObjectSpecifier { .element(Browser.window, .ordinal(.every), of: .application) }
    static func everyTab(_ browser: Browser, window id: Int) -> ObjectSpecifier { .element(browser.tabClass, .ordinal(.every), of: browser.window(id)) }
    static func tab(_ browser: Browser, window id: Int, index: Int) -> ObjectSpecifier { .element(browser.tabClass, .index(index), of: browser.window(id)) }

    static func windowIDs() -> AppleEventRequest { .get(.property(Browser.id, of: everyWindow())) }

    static func tabProperty(_ browser: Browser, window id: Int, _ property: FourCC) -> AppleEventRequest {
        .get(.property(property, of: everyTab(browser, window: id)))
    }

    static func windowName(_ browser: Browser, _ id: Int) -> AppleEventRequest { .get(.property(Browser.name, of: browser.window(id))) }

    /// The index of the window's current tab: Safari's `index of current tab`, Chrome's `active tab index`.
    static func activeIndex(_ browser: Browser, window id: Int) -> AppleEventRequest {
        switch browser {
        case .safari: return .get(.property(Browser.index, of: .property(browser.currentTabProperty, of: browser.window(id))))
        case .chrome: return .get(.property("acTI", of: browser.window(id)))
        }
    }

    static func setActiveIndex(_ browser: Browser, window id: Int, to index: Int) -> AppleEventRequest {
        switch browser {
        case .safari: return .set(.property(browser.currentTabProperty, of: browser.window(id)), to: .specifier(tab(browser, window: id, index: index)))
        case .chrome: return .set(.property("acTI", of: browser.window(id)), to: .integer(index))
        }
    }

    static func countTabs(_ browser: Browser, window id: Int) -> AppleEventRequest {
        AppleEventRequest(eventClass: "core", eventID: "cnte",
                          parameters: [AEField(.directObject, .specifier(browser.window(id))), AEField("kocl", .type(browser.tabClass))],
                          name: "count", readOnly: true)
    }

    /// `make new tab at end of tabs of window id … with properties {URL: …}`.
    static func makeTab(_ browser: Browser, window id: Int, url: String) -> AppleEventRequest {
        AppleEventRequest(eventClass: "core", eventID: "crel", parameters: [
            AEField("kocl", .type(browser.tabClass)),
            AEField("insh", .insertion(.end, everyTab(browser, window: id))),
            AEField("prdt", .record(AERecord(fields: [AEField(browser.urlProperty, .text(url))]))),
        ], name: "make")
    }

    /// A new window: Safari makes a document showing the URL; Chrome makes a window whose tab is then pointed at it.
    static func makeWindow(_ browser: Browser, url: String) -> AppleEventRequest {
        switch browser {
        case .safari:
            return AppleEventRequest(eventClass: "core", eventID: "crel", parameters: [
                AEField("kocl", .type("docu")), AEField("prdt", .record(AERecord(fields: [AEField("pURL", .text(url))]))),
            ], name: "make")
        case .chrome:
            return AppleEventRequest(eventClass: "core", eventID: "crel", parameters: [AEField("kocl", .type(Browser.window))], name: "make")
        }
    }

    static func setURL(_ browser: Browser, tab: ObjectSpecifier, url: String) -> AppleEventRequest {
        .set(.property(browser.urlProperty, of: tab), to: .text(url))
    }

    static func close(_ specifier: ObjectSpecifier) -> AppleEventRequest {
        AppleEventRequest(eventClass: "core", eventID: "clos", parameters: [AEField(.directObject, .specifier(specifier))], name: "close")
    }

    /// `do JavaScript … in tab`: the code is a text parameter, never script source.
    static func safariJavaScript(_ code: String, in tab: ObjectSpecifier) -> AppleEventRequest {
        AppleEventRequest(eventClass: "sfri", eventID: "dojs",
                          parameters: [AEField(.directObject, .text(code)), AEField("dcnm", .specifier(tab))], name: "do JavaScript")
    }
}
