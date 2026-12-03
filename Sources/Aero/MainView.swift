import AeroBrowser
import AeroLink
import AppKit
import SwiftUI

/// Monochrome palette: black surfaces, hairline borders, white text, one accent.
enum Theme {
    static let background = Color.black
    static let sidebar = Color(white: 0.043)
    static let surface = Color(white: 0.075)
    static let raised = Color(white: 0.11)
    static let border = Color(white: 0.16)
    static let text = Color(white: 0.96)
    static let secondary = Color(white: 0.55)
    static let tertiary = Color(white: 0.36)
    static let accent = Color(red: 0.55, green: 0.64, blue: 1.0)
    static let success = Color(red: 0.36, green: 0.84, blue: 0.55)
    static let failure = Color(red: 1.0, green: 0.42, blue: 0.42)
    static let attention = Color(red: 1.0, green: 0.72, blue: 0.3)
}

/// Aero's window: what it did on this computer, in a list, and the one picked in full. Texting Aero happens on the
/// iPhone; here the person can follow the work, stop it, and allow or refuse what it asks.
struct MainView: View {
    @ObservedObject var work: WorkLog
    @ObservedObject var setup: AppDelegate

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(work: work, setup: setup)
                .frame(width: 270)
            Rectangle().fill(Theme.border).frame(width: 1)
            VStack(spacing: 0) {
                if setup.showingSettings {
                    SettingsView(setup: setup, work: work)
                } else {
                    if !setup.isReady(work) { SetupBanner(setup: setup).arrives() }
                    ZStack {
                        if let record = work.selected {
                            WorkView(work: work, record: record).transition(.opacity)
                        } else {
                            EmptyState(work: work).transition(.opacity)
                        }
                    }
                }
            }
            .moves(with: setup.isReady(work))
            .moves(with: work.selected == nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
        }
        .foregroundStyle(Theme.text)
        .background(Theme.background)
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 480)
        .preferredColorScheme(.dark)
        .alert(work.problem ?? "", isPresented: Binding(get: { work.problem != nil }, set: { if !$0 { work.problem = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

private struct SetupBanner: View {
    @ObservedObject var setup: AppDelegate

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.yellow).frame(width: 7, height: 7)
            Text("Finish setting up so Aero can use this computer").font(.system(size: 13))
            Spacer()
            Button("Finish Setup") { setup.showSetup() }.buttonStyle(PillButtonStyle())
        }
        .padding(.horizontal, 20).padding(.top, 40).padding(.bottom, 12)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

private struct EmptyState: View {
    @ObservedObject var work: WorkLog

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "iphone").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.secondary)
            Text("Text Aero from your iPhone").font(.system(size: 20, weight: .semibold))
            Text("When Aero does something on this computer for you, it shows up here: what you asked, each step, and how it went. You can stop it, or allow what it asks, from here too.")
                .font(.system(size: 13)).multilineTextAlignment(.center).foregroundStyle(Theme.secondary).lineSpacing(3)
                .frame(maxWidth: 440)
            if let failure = HostRuntime.shared.linkFailure {
                Text("Aero couldn’t get ready to hear from your iPhone: \(failure)")
                    .font(.system(size: 12)).multilineTextAlignment(.center).foregroundStyle(Theme.failure).frame(maxWidth: 440)
            } else if work.answering != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Aero is answering your text…").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                .transition(.opacity)
            }
            Button("Pair Your iPhone…") { PairPhoneWindow.shared.show() }
                .buttonStyle(PillButtonStyle(prominent: !hasPairedPhone)).padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .moves(with: work.answering != nil)
    }

    private var hasPairedPhone: Bool { HostRuntime.shared.link?.pairing.devices.isEmpty == false }
}

// MARK: - Settings

private struct SettingsView: View {
    @ObservedObject var setup: AppDelegate
    @ObservedObject var work: WorkLog

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings").font(.system(size: 20, weight: .semibold))
                    Text(setup.isReady(work) ? "Ready when you are." : "Finish these so Aero can use this computer.")
                        .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        .contentTransition(.opacity)
                }
                .moves(with: setup.isReady(work))

                section("Permissions") {
                    row(setup.accessibilityReady, "Accessibility",
                        permissionLine(setup.accessibilityReady, .accessibility, needed: "Needed to use the apps on this computer")) {
                        Button(setup.accessibilityReady || setup.askedMacOS(for: .accessibility) ? "Open Settings" : "Enable") {
                            if setup.accessibilityReady { setup.openPrivacySettings("Privacy_Accessibility") } else { setup.promptAccessibility() }
                        }.buttonStyle(PillButtonStyle(prominent: !setup.accessibilityReady))
                    }
                    divider
                    row(setup.screenReady, "Screen Recording",
                        permissionLine(setup.screenReady, .screenRecording, needed: "Lets Aero see the windows it works in")) {
                        Button(setup.screenReady || setup.askedMacOS(for: .screenRecording) ? "Open Settings" : "Enable") {
                            if setup.screenReady { setup.openPrivacySettings("Privacy_ScreenCapture") } else { setup.promptScreenRecording() }
                        }.buttonStyle(PillButtonStyle(prominent: !setup.screenReady))
                    }
                    divider
                    row(setup.browsersReady, "Browsers", setup.askingBrowsers ? "Answer macOS's question for each browser…" : setup.browsersLine) {
                        if setup.browsersLine.contains("refused") {
                            Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                        } else if !setup.browsersReady {
                            Button("Allow") { setup.requestBrowserAccess() }
                                .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingBrowsers)
                        }
                    }
                    divider
                    row(setup.mailReady, "Mail", setup.askingMail ? "Answer macOS's question about Mail…" : setup.mailLine) {
                        if setup.mailLine.hasPrefix("Refused") {
                            Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                        } else if !setup.mailReady {
                            Button("Allow") { setup.requestMailAccess() }
                                .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingMail)
                        }
                    }
                }

                section("Thinking") {
                    row(setup.claudeReady(work), "Claude", claudeLine) {
                        if work.status?.planner.available == false, work.status?.planner.detail?.contains("Install") == true {
                            Button("Get Claude Code") { NSWorkspace.shared.open(URL(string: "https://claude.com/claude-code")!) }
                                .buttonStyle(PillButtonStyle(prominent: true))
                        }
                    }
                }

                section("iPhone") {
                    row(pairedPhones > 0 || HostRuntime.shared.cloud != nil, "Your iPhone", phoneLine) {
                        Button(pairedPhones > 0 ? "Pair Another…" : "Pair…") { PairPhoneWindow.shared.show() }
                            .buttonStyle(PillButtonStyle(prominent: pairedPhones == 0 && HostRuntime.shared.cloud == nil))
                    }
                    divider
                    row(setup.allowsCloudPhones && HostRuntime.shared.cloud != nil, "Allow iPhones on my Apple ID", setup.cloudPhonesLine) {
                        Toggle("", isOn: Binding(get: { setup.allowsCloudPhones }, set: { setup.setAllowsCloudPhones($0) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small)
                            .disabled(HostRuntime.shared.cloudOff != nil)
                    }
                    divider
                    row(setup.textsFirst, "Text me first", setup.textsFirstLine) {
                        Toggle("", isOn: Binding(get: { setup.textsFirst }, set: { setup.setTextsFirst($0) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                }

                section("Aero’s Browser") {
                    row(true, "Sites Aero uses for you", "Sign in here once, and Aero can use the site even while you’re away") {
                        Button("Open…") { AeroBrowser.shared.show() }
                            .buttonStyle(PillButtonStyle())
                    }
                }

                section("Power") {
                    row(setup.staysAwake, "Stay awake while plugged in", setup.staysAwakeLine) {
                        Toggle("", isOn: Binding(get: { setup.staysAwake }, set: { setup.setStaysAwake($0) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                }

                section("Your Data") {
                    HStack(spacing: 12) {
                        Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(Theme.failure).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Erase everything").font(.system(size: 13, weight: .medium))
                            Text(setup.erasing ? "Erasing…" : "Your conversation, what Aero remembers and its settings, here and in iCloud")
                                .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 12)
                        Button("Erase…") { setup.confirmErase() }
                            .buttonStyle(PillButtonStyle()).disabled(setup.erasing)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 11)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Aero thinks with Claude: what you text it, and what it sees on this computer while it helps, is sent to Anthropic.")
                    Text("If macOS asks you to quit and reopen after enabling access, reopen this copy of Aero.")
                    Button("Show App in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                        .buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
                .font(.system(size: 12)).foregroundStyle(Theme.tertiary).lineSpacing(2)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, 48).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private var claudeLine: String {
        guard let planner = work.status?.planner else { return "Getting ready…" }
        if planner.available {
            return planner.kind == "claude_api" ? "Ready, with your Claude API key" : "Ready, with Claude Code on your Claude plan"
        }
        return planner.detail ?? "Not ready yet"
    }

    /// How a permission stands: once macOS has asked, where to turn it on, since a System Settings window that was
    /// already open may not list Aero yet.
    private func permissionLine(_ ready: Bool, _ permission: PermissionAsking.Permission, needed: String) -> String {
        if ready { return "Enabled" }
        return setup.askedMacOS(for: permission)
            ? "Turn on Aero in System Settings. Not in the list? Quit System Settings and try again."
            : needed
    }

    private var pairedPhones: Int { HostRuntime.shared.link?.pairing.devices.count ?? 0 }

    private var phoneLine: String {
        switch pairedPhones {
        case 0: return HostRuntime.shared.cloud != nil ? "Reaches Aero through your iCloud" : "Pair it so you can text Aero"
        case 1: return "1 iPhone paired"
        default: return "\(pairedPhones) iPhones paired"
        }
    }

    private var divider: some View { Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 40) }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.tertiary)
            VStack(spacing: 0) { content() }
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border))
        }
    }

    private func row<Accessory: View>(_ ok: Bool, _ title: String, _ detail: String,
                                      @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 16)).foregroundStyle(ok ? Theme.success : Color.yellow)
                .replacesSymbol()
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 12)
            accessory()
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .moves(with: ok)
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @ObservedObject var work: WorkLog
    @ObservedObject var setup: AppDelegate

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Aero").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.secondary)
                Spacer()
                Button { PairPhoneWindow.shared.show() } label: {
                    Image(systemName: "iphone").font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(IconButtonStyle()).help("Pair your iPhone")
            }
            .padding(.leading, 16).padding(.trailing, 10)
            .padding(.top, 40).padding(.bottom, 12)

            Text("WHAT AERO DID").font(.system(size: 10, weight: .semibold)).tracking(0.8).foregroundStyle(Theme.tertiary)
                .padding(.horizontal, 16).padding(.bottom, 6)

            ScrollView {
                LazyVStack(spacing: 2) {
                    if let answering = work.answering { AnsweringRow(request: answering).arrives() }
                    ForEach(work.records) { record in
                        WorkRow(record: record, selected: !setup.showingSettings && work.selected?.id == record.id)
                            .onTapGesture {
                                work.select(record.id)
                                setup.showingSettings = false
                            }
                            .arrives()
                    }
                    if work.records.isEmpty, work.answering == nil {
                        Text("Nothing yet").font(.system(size: 12)).foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 7)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 8)
                .moves(with: work.records.map(\.id))
                .moves(with: work.answering != nil)
            }

            Spacer(minLength: 0)
            Button { setup.showingSettings ? (setup.showingSettings = false) : setup.showSetup() } label: {
                HStack(spacing: 8) {
                    Circle().fill(setup.isReady(work) ? Theme.success : Color.yellow).frame(width: 7, height: 7)
                        .moves(with: setup.isReady(work))
                    Text("Settings").font(.system(size: 12)).lineLimit(1)
                    Spacer()
                    Image(systemName: "gearshape").font(.system(size: 12))
                }
                .foregroundStyle(setup.showingSettings ? Theme.text : Theme.secondary)
                .background(setup.showingSettings ? Theme.raised.opacity(0.5) : .clear)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
        }
        .background(Theme.sidebar)
    }
}

private struct WorkRow: View {
    let record: WorkRecord
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(app: record.apps.first, size: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(WorkText.title(record.request)).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                Text(WorkText.line(record)).font(.system(size: 11))
                    .foregroundStyle(record.state == .waiting ? Theme.attention : Theme.secondary).lineLimit(1)
                    .contentTransition(.opacity)
                    .moves(with: record.wordsChange)
            }
            Spacer(minLength: 0)
            ZStack {
                switch record.state {
                case .working:
                    ProgressView().controlSize(.mini).swaps()
                case .waiting:
                    Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(Theme.attention).swaps()
                case .locked:
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(Theme.secondary).swaps()
                default:
                    Text(WorkText.when(Date(milliseconds: record.startedAt))).font(.system(size: 10)).foregroundStyle(Theme.tertiary)
                        .swaps()
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.raised : hovering ? Theme.surface : .clear)
                .animation(Motion.quick, value: hovering)
        )
        .overlay {
            if record.isLive { RoundedRectangle(cornerRadius: 7).stroke(Theme.accent.opacity(0.35)).transition(.opacity) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .moves(with: record.state)
    }
}

/// Aero answering a text without working on this computer (yet).
private struct AnsweringRow: View {
    let request: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "ellipsis.bubble").font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("Answering your text").font(.system(size: 13)).lineLimit(1)
                if !request.isEmpty {
                    Text(WorkText.title(request)).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            ProgressView().controlSize(.mini)
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
    }
}

// MARK: - Controls

/// An app's icon, found by its bundle ID or its process; a plain tile when neither is known.
struct AppIcon: View {
    let app: LinkApp?
    var size: CGFloat = 20

    var body: some View {
        Group {
            if let image = app.flatMap(Self.icon) {
                Image(nsImage: image).resizable()
            } else {
                RoundedRectangle(cornerRadius: size * 0.22).fill(Theme.raised)
                    .overlay(Image(systemName: "sparkles").font(.system(size: size * 0.5)).foregroundStyle(Theme.secondary))
            }
        }
        .frame(width: size, height: size)
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor static func icon(_ app: LinkApp) -> NSImage? {
        let key = app.bundleID ?? app.name
        if let cached = cache[key] { return cached }
        var image: NSImage?
        if let id = app.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else if let pid = app.pid {
            image = NSRunningApplication(processIdentifier: pid)?.icon
        }
        if let image { cache[key] = image }
        return image
    }
}

struct PillButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(prominent ? Color.black : Theme.text)
            .padding(.horizontal, prominent ? 16 : 10).padding(.vertical, prominent ? 7 : 4)
            .background(Capsule().fill(prominent ? Theme.text : Theme.raised))
            .overlay(Capsule().stroke(prominent ? .clear : Theme.border))
            .opacity(configuration.isPressed ? 0.7 : 1)
            // Pressing shows at once; letting go eases back.
            .animation(configuration.isPressed ? nil : Motion.quick, value: configuration.isPressed)
    }
}

private struct IconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.secondary)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(configuration.isPressed ? Theme.raised : .clear))
            .animation(configuration.isPressed ? nil : Motion.quick, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}
