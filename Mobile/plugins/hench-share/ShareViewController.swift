import CloudKit
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Sharing to Hench from any app (docs/hench-cloud.md, "Sharing to Hench"): a link, some text or photos, with a line
/// of their own, sent to Hench as a message in the conversation. When the Mac is reached through their iCloud it goes
/// at once, as the app's own `image.upload` and `message.send` commands would; otherwise it waits in the app group and
/// the app sends it the next time it opens. The app says which Mac, under which device id, in the app group.
final class ShareViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    let model = ShareModel(context: extensionContext)
    let host = UIHostingController(rootView: ShareView(model: model))
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
    Task { await model.load() }
  }
}

/// What the app and this extension share.
enum Shared {
  static let group = "group.com.getaero.app.mobile"
  static let containerID = "iCloud.com.getaero.app"
  static let zoneID = CKRecordZone.ID(zoneName: "Aero", ownerName: CKCurrentUserDefaultName)
  /// Claude reads a photo best at this many pixels on its longest edge (as the app sends them).
  static let longestEdge: CGFloat = 1568
  /// A photo's JPEG, kept under iCloud's 1 MB a record once it's base64.
  static let mostBytes = 700_000
  static let mostPhotos = 10

  /// The Mac the app is set up with: its id, this iPhone's device id, its name, and whether iCloud reaches it.
  struct Target {
    var mac: String
    var device: String
    var name: String
    var cloud: Bool
  }

  static var target: Target? {
    guard let defaults = UserDefaults(suiteName: group), let mac = defaults.string(forKey: "share.mac"),
      let device = defaults.string(forKey: "share.device"), !mac.isEmpty, !device.isEmpty
    else { return nil }
    return Target(mac: mac, device: device, name: defaults.string(forKey: "share.name") ?? "your computer",
                  cloud: defaults.bool(forKey: "share.cloud"))
  }

  /// Where shares wait for the app: one folder each, with `item.json` and the photos.
  static var waiting: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("Shared", isDirectory: true)
  }
}

/// A photo ready to send: the JPEG, and a small picture for the sheet.
struct SharedPhoto: Identifiable {
  let id = UUID().uuidString.lowercased()
  let jpeg: Data
  let preview: UIImage
}

@MainActor
final class ShareModel: ObservableObject {
  enum Phase: Equatable {
    case loading, ready, sending
    case sent(later: Bool)
    case notSetUp
    case failed(String)
  }

  @Published var phase: Phase = .loading
  @Published var comment = ""
  @Published var links: [URL] = []
  @Published var texts: [String] = []
  @Published var photos: [SharedPhoto] = []
  let target = Shared.target
  private weak var context: NSExtensionContext?

  init(context: NSExtensionContext?) {
    self.context = context
  }

  var isEmpty: Bool { links.isEmpty && texts.isEmpty && photos.isEmpty }

  func load() async {
    guard target != nil else {
      phase = .notSetUp
      return
    }
    for item in context?.inputItems as? [NSExtensionItem] ?? [] {
      for provider in item.attachments ?? [] {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
          if photos.count < Shared.mostPhotos, let photo = await Self.photo(provider) { photos.append(photo) }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
          if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !url.isFileURL,
            !links.contains(url)
          {
            links.append(url)
          }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
          let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)
          let text = ((loaded as? String) ?? (loaded as? Data).flatMap { String(data: $0, encoding: .utf8) })?
            .trimmingCharacters(in: .whitespacesAndNewlines)
          if let text, !text.isEmpty, !texts.contains(text) { texts.append(text) }
        }
      }
    }
    // A link also shared as text is said once.
    texts.removeAll { text in links.contains { $0.absoluteString == text } }
    phase = isEmpty ? .failed("There’s nothing here Hench can take: share a link, some text or photos.") : .ready
  }

  /// What they wrote, then what they shared.
  var message: String {
    var parts: [String] = []
    let own = comment.trimmingCharacters(in: .whitespacesAndNewlines)
    if !own.isEmpty { parts.append(own) }
    parts += texts
    parts += links.map(\.absoluteString)
    return parts.joined(separator: "\n\n")
  }

  func send() {
    guard let target, phase == .ready, !isEmpty else { return }
    phase = .sending
    let text = message
    let photos = photos
    Task {
      var later = !target.cloud
      if target.cloud {
        do {
          try await Self.sendThroughCloud(text: text, photos: photos, to: target)
        } catch {
          later = true
        }
      }
      if later {
        do {
          try Self.keepForApp(text: text, photos: photos)
        } catch {
          phase = .failed("Hench couldn’t take it. Open Hench and try again.")
          return
        }
      }
      phase = .sent(later: later)
      try? await Task.sleep(nanoseconds: later ? 1_600_000_000 : 800_000_000)
      context?.completeRequest(returningItems: nil)
    }
  }

  func cancel() {
    context?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
  }

  // MARK: Sending

  /// Each photo as an `image.upload` command, then the message naming them: saved together, in order.
  static func sendThroughCloud(text: String, photos: [SharedPhoto], to target: Shared.Target) async throws {
    var at = Date()
    func command(_ body: [String: Any]) throws -> CKRecord {
      let uuid = UUID().uuidString.lowercased()
      var json = body
      json["id"] = uuid
      let record = CKRecord(recordType: "Command",
                            recordID: CKRecord.ID(recordName: "command.\(target.mac).\(uuid)", zoneID: Shared.zoneID))
      record["mac"] = target.mac
      record["device"] = target.device
      record["at"] = at
      at = at.addingTimeInterval(0.01)
      record.encryptedValues["json"] = String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
      return record
    }
    var records: [CKRecord] = []
    for photo in photos {
      records.append(try command(["type": "image.upload", "image_id": photo.id, "data": photo.jpeg.base64EncodedString()]))
    }
    var send: [String: Any] = ["type": "message.send", "text": text]
    if !photos.isEmpty { send["images"] = photos.map(\.id) }
    records.append(try command(send))

    let database = CKContainer(identifier: Shared.containerID).privateCloudDatabase
    let (saved, _) = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys, atomically: true)
    for (_, result) in saved {
      if case .failure(let error) = result { throw error }
    }
  }

  /// Leaves it in the app group for the app to send when it next opens.
  static func keepForApp(text: String, photos: [SharedPhoto]) throws {
    guard let waiting = Shared.waiting else { throw CocoaError(.fileNoSuchFile) }
    let folder = waiting.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var names: [String] = []
    for (index, photo) in photos.enumerated() {
      let name = "photo-\(index + 1).jpg"
      try photo.jpeg.write(to: folder.appendingPathComponent(name))
      names.append(name)
    }
    let item: [String: Any] = ["text": text, "photos": names, "at": Date().timeIntervalSince1970 * 1000]
    try JSONSerialization.data(withJSONObject: item).write(to: folder.appendingPathComponent("item.json"))
  }

  // MARK: Photos

  static func photo(_ provider: NSItemProvider) async -> SharedPhoto? {
    guard let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.image.identifier) else { return nil }
    let source: CGImageSource?
    if let url = loaded as? URL {
      source = CGImageSourceCreateWithURL(url as CFURL, nil)
    } else if let data = loaded as? Data {
      source = CGImageSourceCreateWithData(data as CFData, nil)
    } else if let image = loaded as? UIImage, let data = image.jpegData(compressionQuality: 0.95) {
      source = CGImageSourceCreateWithData(data as CFData, nil)
    } else {
      source = nil
    }
    guard let source else { return nil }
    // Upright, and no larger than Claude reads, without decoding the whole picture.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Shared.longestEdge,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let image = UIImage(cgImage: cgImage)
    var quality: CGFloat = 0.8
    var jpeg = image.jpegData(compressionQuality: quality)
    while let data = jpeg, data.count > Shared.mostBytes, quality > 0.3 {
      quality -= 0.15
      jpeg = image.jpegData(compressionQuality: quality)
    }
    guard let jpeg, jpeg.count <= Shared.mostBytes else { return nil }
    let side: CGFloat = 160
    let scale = side / min(image.size.width, image.size.height)
    let previewSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let preview = UIGraphicsImageRenderer(size: previewSize).image { _ in image.draw(in: CGRect(origin: .zero, size: previewSize)) }
    return SharedPhoto(jpeg: jpeg, preview: preview)
  }
}

// MARK: The sheet

struct ShareView: View {
  @ObservedObject var model: ShareModel
  @FocusState private var writing: Bool

  var body: some View {
    NavigationStack {
      content
        .navigationTitle("Hench")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { model.cancel() }
          }
          ToolbarItem(placement: .confirmationAction) {
            if model.phase == .sending {
              ProgressView()
            } else if model.phase == .ready {
              Button("Send") { model.send() }
                .fontWeight(.semibold)
                .disabled(model.isEmpty)
            }
          }
        }
    }
    .preferredColorScheme(.dark)
    .tint(.white)
  }

  @ViewBuilder private var content: some View {
    switch model.phase {
    case .loading:
      ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
    case .notSetUp:
      Notice(symbol: "laptopcomputer", title: "Set up Hench first",
             text: "Open Hench and set it up with your computer. Then you can share links, text and photos to it from any app.")
    case .failed(let reason):
      Notice(symbol: "exclamationmark.triangle.fill", title: "Couldn’t share this", text: reason)
    case .sent(let later):
      Notice(symbol: "checkmark.circle.fill", title: later ? "Saved for Hench" : "Sent to Hench",
             text: later ? "Hench gets it the next time you open the app." : nil)
    case .ready, .sending:
      compose
    }
  }

  private var compose: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        TextField("Add a message", text: $model.comment, axis: .vertical)
          .lineLimit(1...6)
          .focused($writing)
          .padding(14)
          .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        if !model.photos.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              ForEach(model.photos) { photo in
                Image(uiImage: photo.preview)
                  .resizable()
                  .scaledToFill()
                  .frame(width: 76, height: 76)
                  .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                  .accessibilityLabel("Photo")
              }
            }
          }
        }
        ForEach(model.links, id: \.self) { link in
          HStack(spacing: 12) {
            Image(systemName: "link")
              .foregroundStyle(.secondary)
              .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
              Text(link.host() ?? link.absoluteString).font(.subheadline.weight(.semibold)).lineLimit(1)
              Text(link.absoluteString).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(14)
          .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        ForEach(model.texts, id: \.self) { text in
          Text(text)
            .font(.subheadline)
            .lineLimit(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        if let target = model.target {
          Text(target.cloud ? "Hench works on \(target.name)." : "Hench gets it the next time you open the app.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
        }
      }
      .padding(16)
    }
    .onAppear { writing = true }
  }
}

struct Notice: View {
  let symbol: String
  let title: String
  let text: String?

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(.secondary)
      Text(title).font(.title3.weight(.semibold))
      if let text {
        Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
