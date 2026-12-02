import Foundation
import HostKit
import XCTest
@testable import MacScripting

final class CapabilitiesTests: XCTestCase {
    func testAppIntentsFromNotesFixture() throws {
        let actions = try AppIntents.actions(from: Data(AppIntentsFixtures.notes.utf8))
        XCTAssertEqual(actions.map(\.identifier), ["AddFileAttachmentLinkAction", "AddOrRemoveNoteLockLinkAction", "ApplyFormattingLinkAction"])

        let add = actions[0]
        XCTAssertEqual(add.title, "Add File to Note")
        XCTAssertEqual(add.description, "Adds an attachment into a note.")
        XCTAssertFalse(add.opensApp)
        XCTAssertTrue(add.discoverable)
        XCTAssertEqual(add.output, "entity:AttachmentEntity")
        XCTAssertEqual(add.source, "app")
        XCTAssertEqual(add.parameters.map(\.name), ["name", "file", "note"])
        XCTAssertEqual(add.parameters.map(\.type), ["string", "file", "entity:NoteEntity"])
        XCTAssertEqual(add.parameters.map(\.optional), [true, true, false])
        XCTAssertEqual(add.parameters[2].title, "Note")
        XCTAssertEqual(add.parameters[2].description, "The note that an attachment will be added to")

        let lock = actions[1]
        XCTAssertTrue(lock.opensApp)
        XCTAssertEqual(lock.parameters.first?.type, "enum:LockOperation")
        XCTAssertEqual(lock.parameters.first?.cases, ["add", "remove", "toggle"])

        let format = actions[2]
        XCTAssertFalse(format.discoverable)
        XCTAssertTrue(format.opensApp)
        XCTAssertEqual(format.parameters.first?.type, "enum:ChangeOperationType")
        XCTAssertNil(format.parameters.first?.cases, "the fixture leaves this enumeration out")

        let json = try JSONValue.encode(lock)
        XCTAssertEqual(json["opens_app"], true)
        XCTAssertThrowsError(try AppIntents.actions(from: Data("not json".utf8)))
        XCTAssertEqual(try AppIntents.actions(from: Data("{}".utf8)), [])
    }

    func testTypeNames() {
        XCTAssertEqual(AppIntents.typeName(["array": ["wrapper": ["memberValueType": ["entity": ["wrapper": ["typeName": "TagEntity"]]]]]]), "[entity:TagEntity]")
        XCTAssertEqual(AppIntents.typeName(["primitive": ["wrapper": ["typeIdentifier": 8]]]), "date")
        XCTAssertEqual(AppIntents.typeName(["primitive": ["wrapper": ["typeIdentifier": 99]]]), "primitive_99")
        XCTAssertEqual(AppIntents.typeName(["measurement": ["wrapper": ["unitType": 7]]]), "measurement")
    }

    func testProfileOfABuiltBundle() throws {
        let app = try FakeApp.make()
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let profile = try AppCapabilities.profile(appURL: app)

        XCTAssertEqual(profile.name, "Fake")
        XCTAssertEqual(profile.bundleID, "com.thirdhand.tests.fake")
        XCTAssertEqual(profile.version, "1.2")
        XCTAssertTrue(profile.scriptable)
        XCTAssertEqual(profile.scripting?.suites.map(\.name), ["Fake Suite"])
        XCTAssertEqual(profile.scripting?.commands, ["ping", "get", "set"])
        XCTAssertEqual(profile.scripting?.commandCount, 3)
        XCTAssertEqual(profile.scripting?.keyClasses, ["widget"])
        XCTAssertEqual(profile.urlSchemes, [URLScheme(scheme: "fake", name: "Fake link"), URLScheme(scheme: "fake-x", name: "Fake link")])
        XCTAssertEqual(profile.documentTypes.first?.contentTypes, ["public.plain-text"])
        XCTAssertEqual(profile.documentTypes.first?.extensions, ["fake"], "the * wildcard is left out")
        XCTAssertEqual(profile.documentTypes.first?.role, "Editor")
        XCTAssertEqual(profile.appIntents.count, 6, "three in the app, three in its App Intents extension")
        XCTAssertEqual(Set(profile.appIntents.map(\.source)), ["app", "FakeIntents"])
        XCTAssertEqual(profile.appIntentsExtensions, ["Opaque"], "an extension whose actions cannot be read is still listed")
        XCTAssertEqual(profile.siriIntents, ["INCreateNoteIntent", "INSendMessageIntent"])
        XCTAssertTrue(profile.hasShortcutsActions)
        XCTAssertEqual(profile.channels, ["scripting", "shortcuts", "url_scheme", "open_document"])
        XCTAssertEqual(profile.json["counts"]?["discoverable_app_intents"], 4)
        XCTAssertEqual(profile.json["channels"]?[0], "scripting")
    }

    func testProfileOfABundleWithNothing() throws {
        let app = try FakeApp.make(minimal: true)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let profile = try AppCapabilities.profile(appURL: app)
        XCTAssertFalse(profile.scriptable)
        XCTAssertNil(profile.scriptingError)
        XCTAssertFalse(profile.hasShortcutsActions)
        XCTAssertEqual(profile.channels, [])
        XCTAssertThrowsError(try AppCapabilities.profile(appURL: app.appendingPathComponent("Contents/Info.plist"))) {
            XCTAssertEqual(($0 as? HostError)?.code, .notFound)
        }
    }
}

/// A throwaway app bundle in a temporary folder, with each kind of capability.
enum FakeApp {
    static func make(minimal: Bool = false) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thirdhand-fake-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Fake.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "com.thirdhand.tests.fake", "CFBundleName": "Fake", "CFBundleShortVersionString": "1.2"]
        guard !minimal else {
            try write(info, to: app.appendingPathComponent("Contents/Info.plist"))
            return app
        }
        info["NSAppleScriptEnabled"] = true
        info["OSAScriptingDefinition"] = "Fake.sdef"
        info["CFBundleURLTypes"] = [["CFBundleURLName": "Fake link", "CFBundleURLSchemes": ["fake", "FAKE-X"]]]
        info["CFBundleDocumentTypes"] = [["CFBundleTypeName": "Fake text", "CFBundleTypeRole": "Editor", "LSItemContentTypes": ["public.plain-text"],
                                          "CFBundleTypeExtensions": ["fake", "*"], "LSHandlerRank": "Alternate"]]
        info["INIntentsSupported"] = ["INSendMessageIntent"]
        try write(info, to: app.appendingPathComponent("Contents/Info.plist"))
        try Data(sdef.utf8).write(to: resources.appendingPathComponent("Fake.sdef"))
        try metadata(in: app)

        try appex(app, "PlugIns/Siri.appex", ["NSExtension": ["NSExtensionPointIdentifier": BundleInfo.intentsExtensionPoint,
                                                              "NSExtensionAttributes": ["IntentsSupported": ["INCreateNoteIntent", "INSendMessageIntent"]]]])
        let intents = try appex(app, "Extensions/FakeIntents.appex", ["EXAppExtensionAttributes": ["EXExtensionPointIdentifier": BundleInfo.appIntentsExtensionPoint]])
        try metadata(in: intents)
        try appex(app, "Extensions/Opaque.appex", ["EXAppExtensionAttributes": ["EXExtensionPointIdentifier": BundleInfo.appIntentsExtensionPoint]])
        let widget = try appex(app, "PlugIns/Widget.appex", ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]])
        try metadata(in: widget)
        return app
    }

    @discardableResult
    static func appex(_ app: URL, _ path: String, _ info: [String: Any]) throws -> URL {
        let url = app.appendingPathComponent("Contents").appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try write(info, to: url.appendingPathComponent("Contents/Info.plist"))
        return url
    }

    static func metadata(in bundle: URL) throws {
        let folder = bundle.appendingPathComponent("Contents/Resources/Metadata.appintents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(AppIntentsFixtures.notes.utf8).write(to: folder.appendingPathComponent("extract.actionsdata"))
    }

    static func write(_ plist: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
    }

    static let sdef = """
    <?xml version="1.0" encoding="UTF-8"?>
    <dictionary title="Fake">
      <suite name="Fake Suite" code="Fake">
        <command name="ping" code="Fakeping"/>
        <class name="application" code="capp" plural="applications"><element type="widget"/></class>
        <class name="widget" code="Fwdg" plural="widgets"><property name="name" code="pnam" type="text" access="r"/></class>
      </suite>
    </dictionary>
    """
}
