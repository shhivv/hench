import CoreGraphics
import Foundation
import HostEngine
import HostKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import HenchLink

final class PhotosTests: XCTestCase {
    /// A real JPEG of the given size.
    static func jpeg(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testAPhotoIsKeptOnlyWhenItIsAJPEGWithAPlainName() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hench-photos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let photos = LinkPhotos(folder: folder)
        let jpeg = try Self.jpeg(width: 40, height: 30)
        let saved = try photos.save(id: "0F8E2C1A-AAAA-4BBB-8CCC-123456789ABC", base64: jpeg.base64EncodedString())
        XCTAssertEqual(saved, LinkImage(id: "0f8e2c1a-aaaa-4bbb-8ccc-123456789abc", width: 40, height: 30))
        XCTAssertEqual(photos.data(saved.id), jpeg)
        XCTAssertThrowsError(try photos.save(id: "../../etc/passwd", base64: jpeg.base64EncodedString()), "never a path")
        XCTAssertThrowsError(try photos.save(id: "photo-0001", base64: Data("not a photo".utf8).base64EncodedString()))
        XCTAssertThrowsError(try photos.save(id: "photo-0002", base64: Data(count: 2_000_000).base64EncodedString()))
        XCTAssertNil(photos.image("photo-missing"))
    }

    func testAPhotoReachesClaudeWithItsMessageAndTheNextPhoneCanFetchIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-photos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false,
                                             startKillSwitch: false, persistTasks: false), screen: TestScreen(locked: false))
        let harness = ScriptedHarness()
        let home = HenchHome(root: root.appendingPathComponent("home"))
        let link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                                   version: "test", harness: harness, home: home)
        await link.start()
        let phone = PairedDevice(id: "icloud:phone-1", name: "iPhone", model: "", os: "", appVersion: "", tokenHash: "", pairedAt: 0, lastSeenAt: 0)
        let jpeg = try Self.jpeg(width: 64, height: 48)
        let id = "5d7c0a8e-1111-4222-8333-444455556666"

        let missing = try? await link.handleCloud("message.send", ["type": "message.send", "text": "What's this?", "images": [.string(id)]], device: phone)
        XCTAssertNil(missing, "a message whose photo never arrived is refused, so it can be sent again")

        let uploaded = try await link.handleCloud("image.upload", ["type": "image.upload", "image_id": .string(id), "data": .string(jpeg.base64EncodedString())], device: phone)
        XCTAssertEqual(uploaded["width"]?.intValue, 64)
        _ = try await link.handleCloud("message.send", ["type": "message.send", "text": "What's this?", "images": [.string(id)]], device: phone)

        let deadline = Date().addingTimeInterval(5)
        while harness.started.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let start = try XCTUnwrap(harness.started.first)
        XCTAssertEqual(start.photos, [home.photos.appendingPathComponent("\(id).jpg")], "Claude sees the photo")
        XCTAssertTrue(start.request.contains("What's this?"))
        XCTAssertTrue(start.request.contains("[A photo they sent, saved at \(home.photos.path)/\(id).jpg]"), "its tools can use the file")

        let message = await link.allThreads().first { $0.isMain }?.events.first { $0.kind == "user" }
        XCTAssertEqual(message?.images, [LinkImage(id: id, width: 64, height: 48)])

        let fetched = try await link.handleCloud("image.get", ["type": "image.get", "image_id": .string(id)], device: phone)
        XCTAssertEqual(fetched["data"]?.stringValue.flatMap { Data(base64Encoded: $0) }, jpeg)
        await link.stop()
    }

    func testPhotosGoToClaudeCodeAsImageBlocksBeforeTheWords() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hench-photo-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: file)
        let content = PlannerPhotos.content("What's this?", photos: [file])
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content[0]["type"]?.stringValue, "image")
        XCTAssertEqual(content[0]["source"]?["media_type"]?.stringValue, "image/jpeg")
        XCTAssertEqual(content[0]["source"]?["data"]?.stringValue, Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString())
        XCTAssertEqual(content[1], ["type": "text", "text": "What's this?"])
    }
}
