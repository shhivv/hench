import HenchLink
import AppKit
import HostEngine
import ServiceManagement
import SwiftUI

/// The first run's setup: every permission Hench needs, asked one step at a time, while the person is at the Mac
/// (a request from the iPhone can't answer macOS's questions). A later launch shows only the steps still to do that
/// the person hasn't been through, so steps added in an update are asked then. Settings keeps a row for each, to
/// change later.
enum OnboardingStep: String, CaseIterable {
    case welcome
    /// Claude Code, installed and signed in (or an API key): without it Hench can't think, so it comes first.
    case claude
    /// Accessibility and Screen Recording.
    case useThisMac
    /// Calendar, Reminders and Contacts.
    case yourDay
    /// Full Disk Access: Messages, Mail, Notes, browsing, files.
    case everything
    /// Automation: the browsers, Mail and the music app.
    case apps
    /// Staying awake, and the lid helper's Login Items approval.
    case away
    /// Local Network (the link starts here), and pairing.
    case iPhone
}

/// What's been asked, kept in defaults.
struct Onboarding {
    static let seenKey = "OnboardingSeen"
    static let startedKey = "OnboardingStarted"
    /// macOS asks about the local network once the link advertises itself; kept through "Erase everything", since
    /// macOS keeps its answer.
    static let localNetworkKey = "LocalNetworkIntroduced"

    var defaults: UserDefaults = .standard
    /// The link has run on this Mac (its folder is there), so macOS has asked about the local network. Erasing
    /// removes the folder.
    var linkRan: Bool = FileManager.default.fileExists(atPath: HostPaths.supportDirectory.appendingPathComponent("Link").path)

    /// Set up before there was onboarding: the link ran, or it asked macOS for Accessibility.
    var isEarlierInstall: Bool {
        defaults.object(forKey: Self.startedKey) == nil && defaults.object(forKey: Self.localNetworkKey) == nil
            && (linkRan || PermissionAsking.keys.contains { defaults.object(forKey: $0) != nil })
    }

    var isFirstRun: Bool { defaults.object(forKey: Self.startedKey) == nil && !isEarlierInstall }

    var seen: Set<OnboardingStep> {
        Set((defaults.stringArray(forKey: Self.seenKey) ?? []).compactMap(OnboardingStep.init(rawValue:)))
    }

    /// The steps to show: all of them the first time; after that, those not done and not yet seen.
    func steps(done: (OnboardingStep) -> Bool) -> [OnboardingStep] {
        if isFirstRun { return OnboardingStep.allCases }
        let seen = seen
        return OnboardingStep.allCases.filter { $0 != .welcome && !seen.contains($0) && !done($0) }
    }

    func started() { defaults.set(true, forKey: Self.startedKey) }

    func saw(_ step: OnboardingStep) {
        defaults.set(Array(seen.union([step]).map(\.rawValue)).sorted(), forKey: Self.seenKey)
    }

    /// Whether the link may start at launch: macOS's local network question has been asked (or the install is from
    /// before onboarding, when it always started). Otherwise it waits for the iPhone step, so the question comes there.
    var linkMayStart: Bool { defaults.bool(forKey: Self.localNetworkKey) || linkRan || isEarlierInstall }

    func linkStarted() { defaults.set(true, forKey: Self.localNetworkKey) }
}

/// The steps in progress, and where the person is.
struct OnboardingFlow: Equatable {
    var steps: [OnboardingStep]
    var index = 0
    var step: OnboardingStep { steps[index] }
    var isLast: Bool { index == steps.count - 1 }
}

// MARK: - The view

struct OnboardingView: View {
    @ObservedObject var setup: AppDelegate
    @ObservedObject var work: WorkLog
    let flow: OnboardingFlow

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(flow.steps.indices, id: \.self) { index in
                    Capsule().fill(index <= flow.index ? Theme.text : Theme.raised)
                        .frame(width: index == flow.index ? 18 : 6, height: 6)
                }
            }
            .animation(Motion.spring, value: flow.index)
            .padding(.top, 52)

            GeometryReader { proxy in
                ScrollView {
                    content(flow.step)
                        .frame(maxWidth: 520, alignment: .leading)
                        .padding(.horizontal, 32).padding(.vertical, 28)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                        .id(flow.step)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 24)), removal: .opacity))
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .animation(Motion.spring, value: flow.step)

            HStack(spacing: 10) {
                if flow.index > 0 {
                    Button("Back") { setup.onboardingBack() }.buttonStyle(SetupButtonStyle(quiet: true))
                }
                Spacer()
                let primary = primary
                Button(primary.title) { setup.onboardingNext() }
                    .buttonStyle(SetupButtonStyle(prominent: primary.prominent))
                    .disabled(!primary.enabled)
                    .opacity(primary.enabled ? 1 : 0.35)
                    .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 32).padding(.top, 8).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Theme.text)
        .background(Theme.background)
        .task(id: flow.step) {
            // Installing Claude Code or signing in happens elsewhere: notice it while this step shows.
            while flow.step == .claude, !Task.isCancelled {
                await setup.checkClaude()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// The main button. Every step but Claude's can wait ("Not Now"): without Claude, Hench can't answer at all.
    private var primary: (title: String, prominent: Bool, enabled: Bool) {
        let done = setup.onboardingDone(flow.step, work)
        switch flow.step {
        case .welcome: return ("Get Started", true, true)
        case .claude:
            if case .claudeCode = setup.claudeSetup { return ("Use Claude Code", true, true) }
            return ("Continue", true, done)
        default: return (!done ? "Not Now" : flow.isLast ? "Finish" : "Continue", done, true)
        }
    }

    /// Claude Code found and signed in: the person agrees to Hench thinking with it. Otherwise: set it up (a paid
    /// Claude plan), or use an API key, before going on.
    @ViewBuilder
    private var claudePage: some View {
        let privacy = "What you text Hench, and what it sees on this Mac while it helps, is sent to Anthropic."
        switch setup.claudeSetup {
        case .claudeCode(let path, _, _):
            page("Hench runs on your Claude Code", "Hench found Claude Code on this Mac, signed in with \(setup.claudeSetup.account). Hench thinks with it, so what it does counts toward your plan's usage.") {
                StatusRow(ok: true, title: "Claude Code", detail: "Signed in with \(setup.claudeSetup.account) · \((path as NSString).abbreviatingWithTildeInPath)") { EmptyView() }
            } footnote: {
                "Hench never sees your sign-in. \(privacy)"
            }
        case .apiKey:
            page("Hench runs on your API key", "Hench thinks with Claude through your Anthropic API key.") {
                StatusRow(ok: true, title: "Anthropic API key", detail: "Kept in your Keychain on this Mac. What Hench does is billed to your Anthropic account") { EmptyView() }
            } footnote: {
                "Back to Claude Code later? Remove the key in Settings. \(privacy)"
            }
        case .checking:
            page("Think with Claude", "Hench thinks with Claude. Looking for Claude Code on this Mac…") {
                StatusRow(ok: false, title: "Claude Code", detail: "Checking this Mac…") { ProgressView().controlSize(.small) }
            }
        case .notInstalled, .notSignedIn:
            let installed = setup.claudeSetup != .notInstalled
            page("Hench needs Claude", "Hench thinks with Claude Code, on a paid Claude plan. Without Claude, it can't answer you.") {
                StatusRow(ok: false, title: "Claude Code",
                          detail: installed ? "On this Mac, not signed in. Sign in with your Claude account"
                              : "Not on this Mac. Hench installs it in Terminal, then you sign in with your Claude account") {
                    Button(installed ? "Sign In" : "Install and Sign In") { setup.setUpClaudeCode() }
                        .buttonStyle(PillButtonStyle(prominent: true))
                }
                rule
                StatusRow(ok: false, title: "A Claude plan", detail: "Claude Code needs Claude Pro or Max. Already have one? Just sign in", symbol: "creditcard") {
                    Button("See Plans") { NSWorkspace.shared.open(URL(string: "https://claude.com/pricing")!) }
                        .buttonStyle(PillButtonStyle())
                }
            } footnote: {
                "Hench notices as soon as you're signed in. \(privacy)"
            } action: {
                APIKeyEntry(setup: setup)
            }
        }
    }

    @ViewBuilder
    private func content(_ step: OnboardingStep) -> some View {
        switch step {
        case .welcome:
            VStack(alignment: .leading, spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
                Text("Meet Hench").font(.display(30))
                paragraph("Your personal concierge. Text it from your iPhone, and it takes care of things on this Mac for you: your mail, your calendar, the web and your apps.")
                paragraph("First, it needs Claude to think with, and macOS needs to let it work. Each is asked here, one step at a time, and you can change any of them later in Settings.")
            }
        case .claude:
            claudePage
        case .useThisMac:
            page("Let Hench use this Mac", "Hench works in your apps the way you would: it looks at the window, then clicks and types.") {
                StatusRow(ok: setup.accessibilityReady, title: "Accessibility",
                          detail: setup.permissionLine(setup.accessibilityReady, .accessibility, needed: "Lets Hench click, type and use your apps")) {
                    Button(setup.accessibilityReady || setup.askedMacOS(for: .accessibility) ? "Open Settings" : "Allow") {
                        if setup.accessibilityReady { setup.openPrivacySettings("Privacy_Accessibility") } else { setup.promptAccessibility() }
                    }.buttonStyle(PillButtonStyle(prominent: !setup.accessibilityReady))
                }
                rule
                StatusRow(ok: setup.screenReady, title: "Screen Recording",
                          detail: setup.permissionLine(setup.screenReady, .screenRecording, needed: "Lets Hench see the windows it works in")) {
                    Button(setup.screenReady || setup.askedMacOS(for: .screenRecording) ? "Open Settings" : "Allow") {
                        if setup.screenReady { setup.openPrivacySettings("Privacy_ScreenCapture") } else { setup.promptScreenRecording() }
                    }.buttonStyle(PillButtonStyle(prominent: !setup.screenReady))
                }
            } footnote: {
                "If macOS asks you to quit and reopen Hench, do: it picks up where you left off."
            }
        case .yourDay:
            page("Know your day", "Hench keeps up with your calendar, reminders and contacts, so it knows where you need to be, what's due and who you mean.") {
                ForEach(PersonalDataAccess.Kind.allCases, id: \.self) { kind in
                    if kind != .calendar { rule }
                    let refused = setup.personalData.refused.contains(kind)
                    let unasked = setup.personalData.unasked.contains(kind)
                    StatusRow(ok: !refused && !unasked, title: kind.rawValue,
                              detail: refused ? "Turn on Hench in System Settings, under Privacy & Security › \(kind.rawValue)"
                                  : unasked ? personalLine(kind) : "Allowed") {
                        if refused {
                            Button("Open Settings") { setup.openPrivacySettings(kind.settingsSection) }.buttonStyle(PillButtonStyle())
                        }
                    }
                }
            } footnote: {
                "macOS asks once for each. What Hench reads stays on this Mac, in ~/Hench; Claude sees what's relevant when you text Hench."
            } action: {
                if !setup.personalData.unasked.isEmpty {
                    Button(setup.askingPersonalData ? "Answer macOS's questions…" : "Allow") { setup.requestPersonalData() }
                        .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingPersonalData)
                }
            }
        case .everything:
            page("Keep up with everything", "With Full Disk Access, Hench also keeps up with your texts, mail, notes, browsing and recent files, so it knows who's waiting on you and what you're working on.") {
                StatusRow(ok: setup.fullDiskAccess, title: "Full Disk Access",
                          detail: setup.fullDiskAccess ? "Allowed" : "Open System Settings and turn on Hench. Not listed? Drag Hench into the list, or add it with +") {
                    HStack(spacing: 8) {
                        if !setup.fullDiskAccess {
                            Button("Show Hench") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                                .buttonStyle(PillButtonStyle())
                        }
                        Button("Open Settings") { setup.openPrivacySettings("Privacy_AllFiles") }
                            .buttonStyle(PillButtonStyle(prominent: !setup.fullDiskAccess))
                    }
                }
            } footnote: {
                "Optional. macOS doesn't ask for this one: only System Settings can turn it on. Hench only reads; it keeps what it reads in ~/Hench, readable only by you."
            }
        case .apps:
            page("Work in your apps", "Hench uses your browser, Mail and \(setup.musicApp) for you, in the background, even while you're away. macOS asks once for each app, and only you can answer it here.") {
                StatusRow(ok: setup.browsersReady, title: "Browsers",
                          detail: setup.askingBrowsers ? "Answer macOS's question for each browser…" : setup.browsersLine) {
                    if setup.browsersLine.contains("refused") {
                        Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                    } else if !setup.browsersReady {
                        Button("Allow") { setup.requestBrowserAccess() }
                            .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingBrowsers)
                    }
                }
                rule
                StatusRow(ok: setup.mailReady, title: "Mail", detail: setup.askingMail ? "Answer macOS's question about Mail…" : setup.mailLine) {
                    if setup.mailLine.hasPrefix("Refused") {
                        Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                    } else if !setup.mailReady {
                        Button("Allow") { setup.requestMailAccess() }
                            .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingMail)
                    }
                }
                rule
                StatusRow(ok: setup.messagesReady, title: "Messages",
                          detail: setup.askingMessages ? "Answer macOS's question about Messages…" : setup.messagesLine) {
                    if setup.messagesLine.hasPrefix("Refused") {
                        Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                    } else if !setup.messagesReady {
                        Button("Allow") { setup.requestMessagesAccess() }
                            .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingMessages)
                    }
                }
                rule
                StatusRow(ok: setup.notesReady, title: "Notes",
                          detail: setup.askingNotes ? "Answer macOS's question about Notes…" : setup.notesLine) {
                    if setup.notesLine.hasPrefix("Refused") {
                        Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                    } else if !setup.notesReady {
                        Button("Allow") { setup.requestNotesAccess() }
                            .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingNotes)
                    }
                }
                rule
                StatusRow(ok: setup.musicReady, title: setup.musicApp,
                          detail: setup.askingMusic ? "Answer macOS's question about \(setup.musicApp)…" : setup.musicLine) {
                    if setup.musicLine.hasPrefix("Refused") {
                        Button("Open Settings") { setup.openPrivacySettings("Privacy_Automation") }.buttonStyle(PillButtonStyle())
                    } else if !setup.musicReady {
                        Button("Allow") { setup.requestMusicAccess() }
                            .buttonStyle(PillButtonStyle(prominent: true)).disabled(setup.askingMusic)
                    }
                }
            }
        case .away:
            page("Keep working while you're away", "Hench answers from this Mac, so it needs to stay awake: plugged in, and, if you like, with the lid closed.") {
                StatusRow(ok: setup.staysAwake, title: "Stay awake while plugged in", detail: setup.staysAwakeLine) {
                    Toggle("", isOn: Binding(get: { setup.staysAwake }, set: { setup.setStaysAwake($0) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
                rule
                StatusRow(ok: setup.lidState == .on, title: "Keep working with the lid closed",
                          detail: setup.keepsWorkingLidClosed ? setup.lidLine : "Needs your approval once, in System Settings › General › Login Items") {
                    HStack(spacing: 8) {
                        if setup.lidState == .needsApproval {
                            Button("Open Settings") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(PillButtonStyle(prominent: true))
                        }
                        Toggle("", isOn: Binding(get: { setup.keepsWorkingLidClosed }, set: { setup.setKeepsWorkingLidClosed($0) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                }
            } footnote: {
                "The screen still turns off when you close the lid: Hench works without it, and waits for you to unlock for anything that needs the screen. While this is on, choosing Sleep from the Apple menu doesn't sleep this Mac either. On battery, it keeps going down to 20%."
            }
        case .iPhone:
            page("Text Hench from your iPhone", "Your iPhone reaches Hench on the same Wi-Fi, and through your iCloud anywhere else.") {
                StatusRow(ok: !setup.linkWaiting, title: "Local network",
                          detail: setup.linkWaiting ? "macOS asks once whether Hench may find devices on your network: choose Allow"
                              : "Asked. If you chose Don't Allow, turn on Hench in Privacy & Security › Local Network") {
                    if setup.linkWaiting {
                        Button("Allow") { setup.startLink() }.buttonStyle(PillButtonStyle(prominent: true))
                    }
                }
                rule
                StatusRow(ok: setup.pairedPhones > 0 || HostRuntime.shared.cloud != nil, title: "Your iPhone", detail: setup.phoneLine) {
                    Button(setup.pairedPhones > 0 ? "Pair Another…" : "Pair…") { PairPhoneWindow.shared.show() }
                        .buttonStyle(PillButtonStyle(prominent: setup.pairedPhones == 0 && HostRuntime.shared.cloud == nil))
                        .disabled(HostRuntime.shared.link == nil)
                }
            } footnote: {
                "Get Hench on your iPhone, open it, and scan the code from Pair. iPhones signed in to your Apple ID can also reach it through iCloud."
            }
        }
    }

    private func personalLine(_ kind: PersonalDataAccess.Kind) -> String {
        switch kind {
        case .calendar: "Your day and the week ahead, and adding events when you ask"
        case .reminders: "What's due, and adding reminders when you ask"
        case .contacts: "Who people are, their birthdays, and how to reach them"
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    private var rule: some View { Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 40) }

    private func page<Rows: View, Action: View>(_ title: String, _ intro: String, @ViewBuilder rows: () -> Rows,
                                                footnote: () -> String? = { nil },
                                                @ViewBuilder action: () -> Action = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.display(26))
            paragraph(intro)
            VStack(spacing: 0) { rows() }
                .background(Theme.shape.fill(Theme.surface))
                .overlay(Theme.shape.stroke(Theme.border))
                .padding(.top, 6)
            action()
            if let footnote = footnote() {
                Text(footnote).font(.system(size: 12)).foregroundStyle(Theme.tertiary).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Setup's buttons: larger than Settings' pills, the main one filled.
struct SetupButtonStyle: ButtonStyle {
    var prominent = false
    /// Text only (Back).
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(prominent ? Theme.onAccent : quiet ? Theme.secondary : Theme.text)
            .padding(.horizontal, quiet ? 6 : 22).padding(.vertical, 9)
            .frame(minWidth: quiet ? nil : 112)
            .background(Theme.shape.fill(prominent ? Theme.accent : quiet ? .clear : Theme.raised))
            .overlay(Theme.shape.stroke(prominent || quiet ? .clear : Theme.border))
            .contentShape(Theme.shape)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(configuration.isPressed ? nil : Motion.quick, value: configuration.isPressed)
    }
}

/// Setup's other way to Claude: an Anthropic API key, typed in place and checked before going on.
private struct APIKeyEntry: View {
    @ObservedObject var setup: AppDelegate
    @State private var key = ""
    @State private var problem: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Or use an Anthropic API key").font(.system(size: 13, weight: .medium)).padding(.top, 8)
            HStack(spacing: 8) {
                SecureField("sk-ant-…", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(use)
                    .disabled(checking)
                if checking { ProgressView().controlSize(.small) }
                Button("Use Key", action: use)
                    .buttonStyle(PillButtonStyle(prominent: !key.isEmpty))
                    .disabled(key.isEmpty || checking)
            }
            Text(problem ?? "Billed by use to your Anthropic account, instead of a Claude plan. Kept in your Keychain on this Mac."
                 + (HostRuntime.shared.link != nil ? " Hench restarts to switch to it." : ""))
                .font(.system(size: 12)).foregroundStyle(problem == nil ? Theme.tertiary : Theme.failure)
                .fixedSize(horizontal: false, vertical: true)
            Button("Get a key at console.anthropic.com") {
                NSWorkspace.shared.open(URL(string: "https://console.anthropic.com/settings/keys")!)
            }
            .buttonStyle(.plain).foregroundStyle(Theme.accent).font(.system(size: 12))
        }
    }

    private func use() {
        guard !key.isEmpty, !checking else { return }
        checking = true
        problem = nil
        Task {
            problem = await setup.useClaudeKey(key)
            checking = false
            if problem == nil { key = "" }
        }
    }
}

/// A setting or permission: whether it's done, what it is, where it stands, and what to do about it.
struct StatusRow<Accessory: View>: View {
    let ok: Bool
    let title: String
    let detail: String
    /// In place of the not-done circle, for a row that isn't a step to finish.
    var symbol: String?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle.fill" : symbol ?? "circle.dashed")
                .font(.system(size: symbol == nil || ok ? 16 : 13))
                .foregroundStyle(ok ? Theme.success : symbol == nil ? Theme.attention : Theme.secondary)
                .replacesSymbol()
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(3)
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
