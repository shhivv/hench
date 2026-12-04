import Foundation
import HostKit
import ImageIO

/// A photo in a message of theirs: its id (the file's name) and its size in pixels, for laying it out before it loads.
public struct LinkImage: Codable, Hashable, Sendable {
    public var id: String
    public var width: Int
    public var height: Int

    public init(id: String, width: Int, height: Int) {
        self.id = id; self.width = width; self.height = height
    }
}

/// The photos they send Hench, kept as JPEG files in the Hench folder (`photos/<id>.jpg`), so Claude can see them and
/// its tools can use the files. A phone uploads each before the message that carries it (`image.upload`), as one
/// request of its own: a message stays small enough for the local network and for iCloud.
public struct LinkPhotos: Sendable {
    public let folder: URL
    /// The most a photo may weigh: phones send them shrunk to Claude's size, a few hundred kilobytes.
    static let maxBytes = 1_000_000
    static let mostPerMessage = 10

    public init(folder: URL) {
        self.folder = folder
    }

    /// Ids are the phone's (a UUID): letters, digits and dashes only, so one is always a plain file name.
    static func valid(_ id: String) -> Bool {
        (8...64).contains(id.count) && id.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
    }

    func url(_ id: String) -> URL {
        folder.appendingPathComponent("\(id.lowercased()).jpg")
    }

    /// Saves an uploaded photo. Sent again with the same id, it is the same photo: kept as it was.
    func save(id: String, base64: String) throws -> LinkImage {
        guard Self.valid(id) else { throw LinkError.invalid("That photo's id isn't valid.") }
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !data.isEmpty else {
            throw LinkError.invalid("That photo didn't come through.")
        }
        guard data.count <= Self.maxBytes else { throw LinkError.invalid("That photo is too large.") }
        guard data.starts(with: [0xFF, 0xD8, 0xFF]), let size = Self.size(of: data) else {
            throw LinkError.invalid("That isn't a JPEG photo.")
        }
        let file = url(id)
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic])
        }
        return LinkImage(id: id.lowercased(), width: size.width, height: size.height)
    }

    /// A saved photo, as the message that carries it describes it; nil if there is none.
    func image(_ id: String) -> LinkImage? {
        guard Self.valid(id), let data = try? Data(contentsOf: url(id)), let size = Self.size(of: data) else { return nil }
        return LinkImage(id: id.lowercased(), width: size.width, height: size.height)
    }

    /// A saved photo's bytes, for a phone that doesn't have it (`image.get`).
    func data(_ id: String) -> Data? {
        guard Self.valid(id) else { return nil }
        return try? Data(contentsOf: url(id))
    }

    /// Its pixel size, upright (as its orientation shows it).
    static func size(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (height, width) : (width, height)
    }
}

/// Photos as Claude sees them: image blocks before the words, as Claude reads best.
public enum PlannerPhotos {
    /// Claude's image blocks for the files; one that can't be read is left out.
    public static func blocks(_ photos: [URL]) -> [JSONValue] {
        photos.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return ["type": "image",
                    "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(data.base64EncodedString())]]
        }
    }

    /// A message of theirs as content blocks: its photos, then its words.
    public static func content(_ text: String, photos: [URL]) -> [JSONValue] {
        blocks(photos) + (text.isEmpty ? [] : [["type": "text", "text": .string(text)]])
    }
}
