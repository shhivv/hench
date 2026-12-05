import HenchBrowser
import HenchLink
import AppKit
import SwiftUI
import ServiceManagement

/// Hench's colours on the Mac, from design/palette.json like the iPhone app's: black and white, hairline borders,
/// colour only for status.
enum Theme {
    static let background = Palette.background
    static let sidebar = Palette.sidebar
    static let surface = Palette.surface
    static let raised = Palette.raised
    static let border = Palette.border
    static let text = Palette.text
    static let secondary = Palette.secondaryText
    static let tertiary = Palette.tertiaryText
    static let accent = Palette.accent
    static let accentText = Palette.accentText
    static let onAccent = Palette.onAccent
    static let success = Palette.success
    static let failure = Palette.failure
    static let attention = Palette.attention

    /// One corner for every card, button, row and picture, so they read as one family.
    static let radius: CGFloat = 8
    static let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    /// The same corner on small chips (an 18-point icon).
    static let smallShape = RoundedRectangle(cornerRadius: 5, style: .continuous)
}

extension Font {
    /// Titles: the system font (SF), semibold.
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
}

/// Hench's window: what it did on this computer, in a list, and the one picked in full. Texting Hench happens on the
/// iPhone; here the person can follow the work, stop it, and allow or refuse what it asks.
struct MainView: View {
    @ObservedObject var work: WorkLog
    @ObservedObject var setup: AppDelegate

    var body: some View {
        ZStack {
            if let flow = setup.onboarding {
                OnboardingView(setup: setup, work: work, flow: flow).transition(.opacity)
            } else {
                main.transition(.opacity)
            }
        }
        .animation(Motion.fade, value: setup.onboarding == nil)
        .foregroundStyle(Theme.text)
        .background(Theme.background)
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 480)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .alert(work.problem ?? "", isPresented: Binding(get: { work.problem != nil }, set: { if !$0 { work.problem = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private var main: some View {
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
    }
}

private struct SetupBanner: View {
    @ObservedObject var setup: AppDelegate

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.yellow).frame(width: 7, height: 7)
            Text("Finish setting up so Hench can use this computer").font(.system(size: 13))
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
            Text("Text Hench from your iPhone").font(.display(22))
            Text("When Hench does something on this computer for you, it shows up here: what you asked, each step, and how it went. You can stop it, or allow what it asks, from here too.")
                .font(.system(size: 13)).multilineTextAlignment(.center).foregroundStyle(Theme.secondary).lineSpacing(3)
                .frame(maxWidth: 440)
            if let failure = HostRuntime.shared.linkFailure {
                Text("Hench couldn’t get ready to hear from your iPhone: \(failure)")
                    .font(.system(size: 12)).multilineTextAlignment(.center).foregroundStyle(Theme.failure).frame(maxWidth: 440)
            } else if work.answering != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Hench is answering your text…").font(.system(size: 13)).foregroundStyle(Theme.secondary)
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
    /// Which browser Hench uses for websites; Hench also keeps it when they tell it to always use one.
    @AppStorage(WebBrowserChoice.key) private var browserChoice = WebBrowserChoice.theirs.rawValue
    @AppStorage(ProactiveEngine.morningBriefKey) private var morningBrief = true
    @AppStorage(ProactiveEngine.morningBriefAtKey) private var morningBriefAt = ProactiveEngine.morningBriefDefault
    @State private var defaultBrowser = DefaultBrowser.current()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings").font(.display(22))
                    Text(setup.isReady(work) ? "Ready when you are." : "Finish these so Hench can use this computer.")
                        .font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        .contentTransition(.opacity)
                }
                .moves(with: setup.isReady(work))

                section("Permissions") {
                    row(setup.accessibilityReady, "Accessibility",
                        setup.permissionLine(setup.accessibilityReady, .accessibility, needed: "Needed to use the apps on this computer")) {
                        Button(setup.accessibilityReady || setup.askedMacOS(for: .accessibility) ? "Open Settings" : "Enable") {
                            if setup.accessibilityReady { setup.openPrivacySettings("Privacy_Accessibility") } else { setup.promptAccessibility() }
                        }.buttonStyle(PillButtonStyle(prominent: !setup.accessibilityReady))
                    }
                    divider
                    row(setup.screenReady, "Screen Recording",
                        setup.permissionLine(setup.screenReady, .screenRecording, needed: "Lets Hench see the windows it works in")) {
                        Button(setup.screenReady || setup.askedMacOS(for: .screenRecording) ? "Open Settings" : "Enable") {
                            if setup.screenReady { setup.openPrivacySettings("Privacy_ScreenCapture") } else { setup.promptScreenRecording() }
                        }.buttonStyle(PillButtonStyle(prominent: !setup.screenReady))
                    }
                    divider
                    row(setup.personalData.ready, "Calendar, Reminders & Contacts",
                        setup.askingPersonalData ? "Answer macOS's questions…" : setup.personalData.line) {
                        if let refused = setup.personalData.refused.first {
                            Button("Open Settings") { setup.openPrivacySettings(refused.settingsSection) }.buttonStyle(PillButtonStyle())
                        } else if !setup.personalData.ready {
                            Button("Allow") { setup.requestPersonalData() }
                                .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingPersonalData)
                        }
                    }
                    divider
                    row(setup.fullDiskAccess, "Full Disk Access",
                        setup.fullDiskAccess ? "Enabled: Hench keeps up with your texts, mail, notes, browsing and files"
                                             : "Optional: lets Hench keep up with your texts, mail, notes, browsing and files. Turn on Hench in System Settings (add it with + if it isn't listed)") {
                        Button("Open Settings") { setup.openPrivacySettings("Privacy_AllFiles") }
                            .buttonStyle(PillButtonStyle(prominent: !setup.fullDiskAccess))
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
                    divider
                    row(setup.messagesReady, "Messages", setup.askingMessages ? "Answer macOS's question about Messages…" : setup.messagesLine) {
                        if setup.messagesLine.hasPrefix("Refused") {
                            Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                        } else if !setup.messagesReady {
                            Button("Allow") { setup.requestMessagesAccess() }
                                .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingMessages)
                        }
                    }
                    divider
                    row(setup.notesReady, "Notes", setup.askingNotes ? "Answer macOS's question about Notes…" : setup.notesLine) {
                        if setup.notesLine.hasPrefix("Refused") {
                            Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                        } else if !setup.notesReady {
                            Button("Allow") { setup.requestNotesAccess() }
                                .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingNotes)
                        }
                    }
                    divider
                    row(setup.musicReady, setup.musicApp, setup.askingMusic ? "Answer macOS's question about \(setup.musicApp)…" : setup.musicLine) {
                        if setup.musicLine.hasPrefix("Refused") {
                            Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                        } else if !setup.musicReady {
                            Button("Allow") { setup.requestMusicAccess() }
                                .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingMusic)
                        }
                    }
                }

                section("Thinking") {
                    row(setup.claudeReady(work), "Claude", setup.claudeLine(work)) {
                        if !setup.hasClaudeKey, work.status?.planner.available == false,
                           work.status?.planner.detail?.contains("Install") == true {
                            Button("Get Claude Code") { NSWorkspace.shared.open(URL(string: "https://claude.com/claude-code")!) }
                                .buttonStyle(PillButtonStyle(prominent: true))
                        }
                    }
                    divider
                    row(setup.hasClaudeKey, "Anthropic API key",
                        setup.hasClaudeKey ? "In use, from your Keychain. What Hench uses is billed to your Anthropic account"
                                           : "Optional: use your own API key instead of Claude Code") {
                        if setup.hasClaudeKey {
                            Button("Remove…") { setup.removeClaudeKey() }.buttonStyle(PillButtonStyle())
                        } else {
                            Button("Add Key…") { setup.addClaudeKey() }.buttonStyle(PillButtonStyle())
                        }
                    }
                }

                section("iPhone") {
                    row(setup.pairedPhones > 0 || HostRuntime.shared.cloud != nil, "Your iPhone", setup.phoneLine) {
                        Button(setup.pairedPhones > 0 ? "Pair Another…" : "Pair…") { PairPhoneWindow.shared.show() }
                            .buttonStyle(PillButtonStyle(prominent: setup.pairedPhones == 0 && HostRuntime.shared.cloud == nil))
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
                    divider
                    row(setup.textsFirst && morningBrief, "Morning brief", morningBriefLine) {
                        HStack(spacing: 8) {
                            if morningBrief {
                                DatePicker("", selection: briefTime, displayedComponents: .hourAndMinute)
                                    .labelsHidden().datePickerStyle(.field).fixedSize()
                            }
                            Toggle("", isOn: $morningBrief)
                                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                        }
                        .disabled(!setup.textsFirst)
                    }
                }

                section("Websites") {
                    row(browserChoice != WebBrowserChoice.ask.rawValue, "Browser for websites", browserLine) {
                        Picker("", selection: $browserChoice) {
                            Text(defaultBrowser?.name ?? "Your browser").tag(WebBrowserChoice.theirs.rawValue)
                            Text("Hench’s Browser").tag(WebBrowserChoice.hench.rawValue)
                            Text("Ask the first time").tag(WebBrowserChoice.ask.rawValue)
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                    divider
                    row(true, "Hench’s Browser", "Sign in to sites here once, and Hench can use them even while you’re away") {
                        Button("Open…") { HenchBrowser.shared.show() }
                            .buttonStyle(PillButtonStyle())
                    }
                }

                section("Power") {
                    row(setup.staysAwake, "Stay awake while plugged in", setup.staysAwakeLine) {
                        Toggle("", isOn: Binding(get: { setup.staysAwake }, set: { setup.setStaysAwake($0) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                    row(setup.lidState == .on, "Keep working with the lid closed", setup.lidLine) {
                        HStack(spacing: 8) {
                            if setup.lidState == .needsApproval {
                                Button("Open…") { SMAppService.openSystemSettingsLoginItems() }
                                    .buttonStyle(PillButtonStyle())
                            }
                            Toggle("", isOn: Binding(get: { setup.keepsWorkingLidClosed }, set: { setup.setKeepsWorkingLidClosed($0) }))
                                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                        }
                    }
                }

                section("Your Data") {
                    HStack(spacing: 12) {
                        Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(Theme.failure).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Erase everything").font(.system(size: 13, weight: .medium))
                            Text(setup.erasing ? "Erasing…" : "Your conversation, what Hench remembers and its settings, here and in iCloud")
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
                    Text("Hench thinks with Claude: what you text it, and what it sees on this computer while it helps, is sent to Anthropic.")
                    Text("If macOS asks you to quit and reopen after enabling access, reopen this copy of Hench.")
                    HStack(spacing: 16) {
                        Button("Go Through Setup Again") { setup.restartOnboarding() }
                        Button("Show App in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
                .font(.system(size: 12)).foregroundStyle(Theme.tertiary).lineSpacing(2)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, 48).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }

    /// What the browser choice means, in a line.
    /// The brief's time, as the time picker shows it: today at that time.
    private var briefTime: Binding<Date> {
        Binding(get: {
            Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(morningBriefAt * 60))
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            morningBriefAt = (parts.hour ?? 8) * 60 + (parts.minute ?? 0)
        })
    }

    private var morningBriefLine: String {
        guard setup.textsFirst else { return "Needs “Text me first”" }
        return morningBrief ? "Each morning, Hench texts you what the day holds" : "Off"
    }

    private var browserLine: String {
        let theirs = defaultBrowser?.name ?? "your browser"
        switch WebBrowserChoice(rawValue: browserChoice) ?? .theirs {
        case .ask: return "Hench asks the first time a task needs a website, and you can tell it to always use that one"
        case .hench: return "Works while this Mac is locked. You sign in to sites from your iPhone"
        case .theirs: return "\(theirs), where you’re already signed in. While this Mac is locked, Hench’s Browser for sites that need no sign-in"
        }
    }

    private var divider: some View { Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 40) }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1.2).foregroundStyle(Theme.tertiary)
            VStack(spacing: 0) { content() }
                .background(Theme.shape.fill(Theme.surface))
                .overlay(Theme.shape.stroke(Theme.border))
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
                Text("Hench").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.secondary)
                Spacer()
                Button { PairPhoneWindow.shared.show() } label: {
                    Image(systemName: "iphone").font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(IconButtonStyle()).help("Pair your iPhone")
            }
            .padding(.leading, 16).padding(.trailing, 10)
            .padding(.top, 40).padding(.bottom, 12)

            Text("WHAT HENCH DID").font(.system(size: 10, weight: .semibold)).tracking(1.2).foregroundStyle(Theme.tertiary)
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
            .clipped()

            Spacer(minLength: 0)
            SettingsRow(selected: setup.showingSettings, ready: setup.isReady(work)) {
                setup.showingSettings ? (setup.showingSettings = false) : setup.showSetup()
            }
        }
        .background(Theme.sidebar)
    }
}

/// The foot of the sidebar: whether Hench is ready, and the way to Settings. Highlighted like a work row: rounded, inset.
private struct SettingsRow: View {
    let selected: Bool
    let ready: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(ready ? Theme.success : Theme.attention).frame(width: 7, height: 7).moves(with: ready)
                Text("Settings").font(.system(size: 12)).lineLimit(1)
                Spacer()
                Image(systemName: "gearshape").font(.system(size: 12))
            }
            .foregroundStyle(selected || hovering ? Theme.text : Theme.secondary)
            .padding(.horizontal, 8).padding(.vertical, 8)
            .background(
                Theme.shape.fill(selected ? Theme.raised : hovering ? Theme.surface : .clear)
                    .animation(Motion.quick, value: hovering)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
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
            Theme.shape.fill(selected ? Theme.raised : hovering ? Theme.surface : .clear)
                .animation(Motion.quick, value: hovering)
        )
        .overlay {
            if record.isLive { Theme.shape.stroke(Theme.accent.opacity(0.35)).transition(.opacity) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .moves(with: record.state)
    }
}

/// Hench answering a text without working on this computer (yet).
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
            .foregroundStyle(prominent ? Theme.onAccent : Theme.text)
            .padding(.horizontal, prominent ? 16 : 10).padding(.vertical, prominent ? 7 : 4)
            .background(Theme.shape.fill(prominent ? Theme.accent : Theme.raised))
            .overlay(Theme.shape.stroke(prominent ? .clear : Theme.border))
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
            .background(Theme.shape.fill(configuration.isPressed ? Theme.raised : .clear))
            .animation(configuration.isPressed ? nil : Motion.quick, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}
