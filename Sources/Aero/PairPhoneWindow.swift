import AeroLink
import AppKit
import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI

/// What the Pair iPhone window shows: how the iPhone finds Hench (iCloud, or a code for an iPhone on another Apple ID),
/// the phones paired, and whether Claude is ready to think.
@MainActor
final class PairPhoneModel: ObservableObject {
    @Published var link: String?
    @Published var expires: Date?
    @Published var devices: [PairedDevice] = []
    @Published var connected: Set<String> = []
    @Published var planner: LinkPlannerStatus?
    @Published var now = Date()
    @Published var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginItemError: String?

    private var timer: Timer?

    var coordinator: LinkCoordinator? { HostRuntime.shared.link }
    var failure: String? { HostRuntime.shared.linkFailure }
    /// iPhones on the person's Apple ID find Aero through iCloud, without the code.
    var throughICloud: Bool {
        HostRuntime.shared.cloud != nil && UserDefaults.standard.object(forKey: CloudSync.allowsPhonesKey) as? Bool ?? true
    }

    func start() {
        newCode()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func newCode() {
        guard let made = coordinator?.pairingLink() else {
            link = nil
            return
        }
        link = made.url
        expires = made.expires
    }

    func refresh() {
        now = Date()
        guard let coordinator else { return }
        // Expired, or used up by a phone that just paired: show a fresh one for the next.
        if link == nil || coordinator.pairing.openCode == nil { newCode() }
        devices = coordinator.pairing.devices
        connected = coordinator.server.connectedDeviceIDs
        Task { planner = await coordinator.plannerStatus }
    }

    /// Aero answers texts only while it runs on this computer, so it can open when the person logs in.
    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    func remove(_ device: PairedDevice) {
        coordinator?.revoke(deviceID: device.id)
        refresh()
    }
}

struct PairPhoneView: View {
    @ObservedObject var model: PairPhoneModel
    /// With iCloud, the code is only for an iPhone on another Apple ID, so it waits behind a button.
    @State private var showsCode = false

    var body: some View {
        VStack(spacing: 18) {
            if model.throughICloud {
                VStack(spacing: 8) {
                    Image(systemName: "icloud").font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
                    Text("Your iPhone finds Hench").font(.display(22))
                    Text("Open Hench on an iPhone signed in to your Apple ID. It connects to this computer through iCloud by itself, with nothing to scan.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                if showsCode {
                    VStack(spacing: 10) {
                        Text("For an iPhone on another Apple ID, open Hench on it and scan this code.")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        code.animation(Motion.fade, value: model.link)
                    }
                    .transition(.opacity)
                } else {
                    Button("iPhone on another Apple ID?") { withAnimation(Motion.fade) { showsCode = true } }
                        .buttonStyle(.link).font(.callout)
                }
            } else {
                VStack(spacing: 6) {
                    Text("Pair your iPhone").font(.display(22))
                    Text("Open Hench on your iPhone and scan this code. Then you text Hench from your iPhone, and Hench can use this computer for you.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                code
                    .animation(Motion.fade, value: model.link)
            }
            Divider()
            devices
            Divider()
            plannerRow
            Toggle(isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open Hench when you log in").font(.callout)
                    Text(model.loginItemError ?? "Hench answers your texts only while it’s open on this computer.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
        }
        .padding(24)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    @ViewBuilder private var code: some View {
        if let link = model.link, let image = QRCode.image(link) {
            VStack(spacing: 10) {
                Image(nsImage: image)
                    .interpolation(.none).resizable().frame(width: 220, height: 220)
                    .padding(12).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 14))
                    .id(link)
                    .transition(.opacity)
                HStack(spacing: 10) {
                    Text(expiry).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    Button("New Code") { model.newCode() }.controlSize(.small)
                    // For the Simulator, or to open on a phone through Universal Clipboard.
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link, forType: .string)
                    }.controlSize(.small)
                }
            }
        } else {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(model.failure.map { "Hench can’t hear from your iPhone right now: \($0)" } ?? "Getting ready…")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(height: 244)
        }
    }

    private var expiry: String {
        guard let expires = model.expires else { return "" }
        let left = max(0, Int(expires.timeIntervalSince(model.now)))
        return String(format: "Works once · expires in %d:%02d", left / 60, left % 60)
    }

    @ViewBuilder private var devices: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paired iPhones").font(.headline)
            if model.devices.isEmpty {
                Text("None yet.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.devices) { device in
                HStack(spacing: 10) {
                    Image(systemName: "iphone").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name)
                        Text(status(of: device)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.connected.contains(device.id) {
                        Circle().fill(.green).frame(width: 7, height: 7)
                    }
                    Button("Remove") { model.remove(device) }.controlSize(.small)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.fade, value: model.devices.map(\.id))
        .animation(Motion.fade, value: model.connected)
    }

    private func status(of device: PairedDevice) -> String {
        if model.connected.contains(device.id) { return "Connected" }
        let seen = Date(timeIntervalSince1970: Double(device.lastSeenAt) / 1000)
        return "Last seen " + RelativeDateTimeFormatter().localizedString(for: seen, relativeTo: model.now)
    }

    @ViewBuilder private var plannerRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: model.planner?.available == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(model.planner?.available == true ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(thinking)
                    .font(.callout)
                Text(model.planner?.detail ?? model.planner?.model ?? "Checking…").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private var thinking: String {
        guard let planner = model.planner else { return "Claude" }
        guard planner.available else { return "Claude isn’t ready" }
        return planner.kind == "claude_api" ? "Thinks with Claude, with your Claude API key" : "Thinks with Claude Code, on your Claude plan"
    }
}

enum QRCode {
    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let representation = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

@MainActor
final class PairPhoneWindow {
    static let shared = PairPhoneWindow()
    private var window: NSWindow?
    private let model = PairPhoneModel()

    func show() {
        if window == nil {
            // The window takes the view's height and follows it, so showing the code grows the window instead of
            // pushing the text under the title bar and the paired iPhones off the bottom.
            let controller = NSHostingController(rootView: PairPhoneView(model: model))
            controller.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable]
            window.title = "Pair iPhone"
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
