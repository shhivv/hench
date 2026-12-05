import HenchLink
import AppKit
import ApplicationServices
import SwiftUI

/// How Hench thinks, as setup sees it: the person's Claude Code, or their API key, or neither yet.
enum ClaudeSetup: Equatable {
    case checking, notInstalled
    case notSignedIn(path: String)
    /// Signed in; `plan` is the Claude plan ("pro", "max", …) when it's a Claude account.
    case claudeCode(path: String, method: String?, plan: String?)
    case apiKey

    var isReady: Bool {
        switch self {
        case .claudeCode, .apiKey: true
        default: false
        }
    }

    /// "Claude Pro", or how else it's signed in.
    var account: String {
        guard case .claudeCode(_, let method, let plan) = self else { return "" }
        if let plan, !plan.isEmpty, method == "claude.ai" || method == nil { return "Claude \(plan.prefix(1).uppercased() + plan.dropFirst())" }
        return method == "claude.ai" || method == nil ? "your Claude account" : "your Anthropic Console account"
    }
}

/// Whether Anthropic accepts an API key: listing models, which costs nothing.
enum ClaudeKeyCheck {
    case accepted, refused, unknown

    static func check(_ key: String) async -> ClaudeKeyCheck {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=1")!)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(ClaudeAPIHarness.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.timeoutInterval = 15
        guard let (_, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse else {
            return .unknown
        }
        switch http.statusCode {
        case 200: return .accepted
        case 401, 403: return .refused
        default: return .unknown
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    private var didStart = false
    private var mainWindow: NSWindow?
    private var permissionTimer: Timer?
    /// What Hench did on this computer, as the conversation with the iPhone goes on.
    let work = WorkLog()
    @Published var accessibilityReady = false
    @Published var screenReady = false
    /// Every installed browser lets Hench send it Apple Events, and how that stands, in a line.
    @Published var browsersReady = false
    @Published var browsersLine = ""
    @Published var askingBrowsers = false
    private var browsersCheckedAt = Date.distantPast
    /// Hench may control Mail, which holds the person's email, and how that stands, in a line.
    @Published var mailReady = false
    @Published var mailLine = ""
    @Published var askingMail = false
    /// Hench may control their music app (Spotify, or Music without it), so music plays without the app coming forward.
    @Published var musicReady = false
    @Published var musicLine = ""
    @Published var askingMusic = false
    var musicApp: String { AppAccess.musicPlayer.name }
    /// Hench may control Messages, to send texts they approve (reading them needs Full Disk Access).
    @Published var messagesReady = false
    @Published var messagesLine = ""
    @Published var askingMessages = false
    @Published var notesReady = false
    @Published var notesLine = ""
    @Published var askingNotes = false
    /// Calendar, Reminders and Contacts: what Hench keeps up with (`ContextKeeper`).
    @Published var personalData = PersonalDataAccess.summary()
    @Published var askingPersonalData = false
    /// Full Disk Access: Messages, Mail, Notes and Safari for Hench's context. Only System Settings grants it.
    @Published var fullDiskAccess = FullDiskAccess.granted
    /// The main window shows settings in place of the work.
    @Published var showingSettings = false
    /// Setup, step by step, in place of the window's contents: the first run, and steps added since.
    @Published var onboarding: OnboardingFlow?
    private let onboardingRecord = Onboarding()
    /// The link waits for setup's iPhone step on a first run, so macOS's local network question comes there.
    @Published var linkWaiting = false
    /// Claude for setup, checked on its own: the link, which checks it too, may not run yet.
    @Published var claudeSetup = ClaudeSetup.checking
    /// "Allow iPhones on my Apple ID": iPhones signed in to the same Apple ID reach Hench through iCloud.
    @Published var allowsCloudPhones = UserDefaults.standard.object(forKey: CloudSync.allowsPhonesKey) as? Bool ?? true
    /// "Text me first": Hench texts when something is worth it (new mail that needs them, its own follow-ups).
    @Published var textsFirst = UserDefaults.standard.object(forKey: ProactiveEngine.textsFirstKey) as? Bool ?? true
    /// "Stay awake while plugged in": this computer doesn't sleep when idle, so Hench can answer.
    @Published var staysAwake = HostRuntime.shared.stayAwake.whilePluggedIn
    /// "Keep working with the lid closed", and where it stands (its helper needs allowing once).
    @Published var keepsWorkingLidClosed = HostRuntime.shared.lidAwake.isEnabled
    @Published var lidState = HostRuntime.shared.lidAwake.state

    /// Claude can think for Hench here: Claude Code installed and signed in, or a Claude API key saved. Not known yet
    /// counts as ready, so setup isn't asked for while Hench is still checking.
    func claudeReady(_ work: WorkLog) -> Bool { work.status?.planner.available ?? true }

    func isReady(_ work: WorkLog) -> Bool { accessibilityReady && claudeReady(work) }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Log.info("applicationWillFinishLaunching")
        // Dark only, like the iPhone app: every window, sheet and alert, not just the main one.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // Started by the bridge: no Dock icon and no windows until the user opens the app.
        if HostLaunch.headless { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("applicationDidFinishLaunching — starting services")
        guard !didStart else { return }
        didStart = true
        HostRuntime.shared.linkStarted = { [weak self] link in self?.work.follow(link) }
        HostRuntime.shared.approvalWindow = { [weak self] in self?.approvalWindow ?? ApprovalPrompter.Window() }
        HostRuntime.shared.lidAwake.onChange = { [weak self] state in
            Log.info("Lid closed: \(state)")
            Task { @MainActor in self?.lidState = state }
        }
        HostRuntime.shared.start()
        // CloudKit's pushes tell Hench Cloud a phone left a command. Only a copy signed for iCloud can receive them.
        if CloudEntitlement.missing == nil { NSApp.registerForRemoteNotifications() }

        work.isShowing = { [weak self] in
            guard let window = self?.mainWindow else { return false }
            return window.isVisible && window.occlusionState.contains(.visible)
        }
        menuBar = MenuBarItem(open: { [weak self] in self?.openFromMenuBar() }, settings: { [weak self] in
            self?.openFromMenuBar()
            self?.showSetup()
        })
        if !HostLaunch.headless { showMain() }
        closeEmptySettingsWindow()
        refreshPermissions()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
                // Allowing the lid helper happens in System Settings: notice it as soon as it does.
                if self?.lidState == .needsApproval { HostRuntime.shared.lidAwake.nudge() }
            }
        }
        linkWaiting = HostRuntime.shared.linkWaits
        if !HostLaunch.headless { Task { await beginOnboardingIfNeeded() } }

        Log.info("setup done")
    }

    // MARK: - iCloud pushes

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Log.info("Registered for iCloud pushes")
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Hench Cloud still works without pushes, fetching every 10 seconds.
        Log.info("Could not register for iCloud pushes: \(error.localizedDescription)")
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Task { await HostRuntime.shared.cloud?.fetchNow() }
    }

    /// Turns "Allow iPhones on my Apple ID" on or off.
    func setAllowsCloudPhones(_ on: Bool) {
        allowsCloudPhones = on
        if let cloud = HostRuntime.shared.cloud {
            Task { await cloud.setAllowsPhones(on) }
        } else {
            UserDefaults.standard.set(on, forKey: CloudSync.allowsPhonesKey)
        }
    }

    /// Turns "Text me first" on or off.
    func setTextsFirst(_ on: Bool) {
        textsFirst = on
        if let proactive = HostRuntime.shared.proactive {
            Task { await proactive.setTextsFirst(on) }
        } else {
            UserDefaults.standard.set(on, forKey: ProactiveEngine.textsFirstKey)
        }
    }

    /// Turns "Stay awake while plugged in" on or off.
    func setStaysAwake(_ on: Bool) {
        staysAwake = on
        HostRuntime.shared.stayAwake.setWhilePluggedIn(on)
    }

    /// Turns "Keep working with the lid closed" on (asking macOS for its helper, the first time) or off. Off only lets
    /// the computer sleep again: the helper stays allowed, so turning it back on needs nothing more.
    func setKeepsWorkingLidClosed(_ on: Bool) {
        keepsWorkingLidClosed = on
        let lid = HostRuntime.shared.lidAwake
        lid.setEnabled(on)
        guard on else { return }
        do {
            let setup = try LidHelperClient.shared.register()
            Log.info("Lid helper: \(setup)")
        } catch {
            Log.info("Lid helper not registered: \(error.localizedDescription)")
            lidState = .failed("macOS didn't take Hench's helper: \(error.localizedDescription)")
        }
        lid.nudge()
    }

    var lidLine: String {
        switch lidState {
        case .off:
            return keepsWorkingLidClosed ? "Starting…" : "Off: closing the lid puts your Mac to sleep, and Hench with it"
        case .needsApproval:
            return "Allow Hench in System Settings › General › Login Items, under Allow in the Background"
        case .on:
            return "Closing the lid or choosing Sleep won't put your Mac to sleep. On battery, until \(LidAwake.batteryFloor)%"
        case .paused(let why):
            return "Sleeping as usual for now: \(why.prefix(1).lowercased() + why.dropFirst())"
        case .failed(let why):
            return why
        }
    }

    var staysAwakeLine: String {
        staysAwake ? "So Hench can answer while you're away. On battery, only while it's working"
            : "Off: it stays awake only while Hench is working"
    }

    /// Hench is erasing what it keeps; the app relaunches when it's done.
    @Published var erasing = false

    /// "Erase everything" (Settings), once the person confirms: Hench's copy in iCloud goes first, and if that fails
    /// nothing is erased; the rest is erased by the launch that follows straight away.
    func confirmErase() {
        let alert = NSAlert()
        alert.messageText = "Erase everything Hench keeps?"
        alert.informativeText = "Your conversation with Hench, what it remembers about you, the files it saved, your paired iPhones and Hench's settings are deleted from this Mac and from your iCloud. Hench then starts again as new. This can't be undone."
        alert.alertStyle = .critical
        let erase = alert.addButton(withTitle: "Erase Everything")
        erase.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        erasing = true
        Task { @MainActor in
            do {
                try await HostRuntime.shared.eraseEverything()
                relaunch()
            } catch {
                erasing = false
                work.problem = "Hench couldn't erase its copy in iCloud, so nothing was erased. Check that this Mac is online and signed in to iCloud, then try again."
                Log.info("Erase failed: \(error)")
            }
        }
    }

    /// Whether Hench thinks with the person's own Anthropic API key instead of their Claude Code. Chosen at launch, so
    /// a change restarts Hench.
    @Published private(set) var hasClaudeKey = KeychainHelper.claudeKey() != nil

    /// Asks for an Anthropic API key, keeps it in the Keychain and restarts Hench to think with it.
    func addClaudeKey() {
        let alert = NSAlert()
        alert.messageText = "Use your Anthropic API key?"
        alert.informativeText = "Hench thinks with Claude through your key instead of Claude Code. What it uses is billed to your Anthropic account (console.anthropic.com). The key stays in your Keychain on this Mac. Hench restarts to switch."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "sk-ant-…"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save and Restart")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.looksLikeClaudeKey(key) else {
            tell("That isn’t an Anthropic API key", "Keys start with sk-ant-. Make one at console.anthropic.com, under API Keys.")
            return
        }
        do {
            try KeychainHelper.saveClaudeKey(key)
        } catch {
            tell("Hench couldn’t save the key", "\(error.localizedDescription)")
            return
        }
        Log.info("Saved a Claude API key; restarting to think with it")
        relaunch()
    }

    /// Forgets the key and restarts Hench to think with the person's Claude Code again.
    func removeClaudeKey() {
        let alert = NSAlert()
        alert.messageText = "Stop using your API key?"
        alert.informativeText = "Hench goes back to thinking with your own Claude Code on this Mac, signed in with your Claude account. The key is deleted from your Keychain. Hench restarts to switch."
        alert.addButton(withTitle: "Remove and Restart")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        KeychainHelper.deleteClaudeKey()
        Log.info("Removed the Claude API key; restarting to think with Claude Code")
        relaunch()
    }

    nonisolated static func looksLikeClaudeKey(_ key: String) -> Bool {
        key.hasPrefix("sk-ant-") && key.count > 20 && !key.contains(where: \.isWhitespace)
    }

    private func tell(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    /// Opens this copy of Hench again once this one has quit.
    private func relaunch() {
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/bin/sh")
        reopen.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\"",
                            Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        do { try reopen.run() } catch { Log.info("Could not reopen Hench: \(error)") }
        NSApp.terminate(nil)
    }

    var textsFirstLine: String {
        textsFirst ? "Hench texts you when something needs you, like an email" : "Off: Hench texts first only for reminders you ask for"
    }

    /// What the setting means now, in a line.
    var cloudPhonesLine: String {
        if HostRuntime.shared.cloudOff != nil { return "Not available: this copy of Hench isn't signed for iCloud" }
        return allowsCloudPhones ? "Your iPhone reaches Hench through your iCloud, from anywhere" : "Off: your iPhone reaches Hench only on this network"
    }

    /// Hench's H in the menu bar, where it lives while its window is closed.
    private var menuBar: MenuBarItem?

    private func openFromMenuBar() {
        HostLaunch.headless = false
        showMain()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if HostLaunch.headless {
            HostLaunch.headless = false
            NSApp.setActivationPolicy(.regular)
        }
        showMain()
        return true
    }

    func showMain() {
        if mainWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Hench"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            // An empty toolbar gives the window a modern Mac title bar's height, so the traffic lights sit inset from
            // the corner instead of tight against it.
            window.toolbar = NSToolbar(identifier: "HenchMain")
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(Theme.background)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MainView(work: work, setup: self))
            window.setFrameAutosaveName("HenchMain")
            if !window.setFrameUsingName("HenchMain") { window.center() }
            // In the Dock only while the window is open: closed, Hench lives in the menu bar.
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                Task { @MainActor in NSApp.setActivationPolicy(.accessory) }
            }
            mainWindow = window
        }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// SwiftUI opens the app's one scene, an empty Settings window, at launch on recent macOS; Hench's settings are
    /// in the main window. Close it whenever it shows, and show the real settings if someone opened it on purpose.
    private func closeEmptySettingsWindow() {
        let isSettings: (NSWindow) -> Bool = { $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" }
        for delay in [0.0, 0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSApp.windows.filter(isSettings).forEach { $0.close() }
            }
        }
        let launched = Date()
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow, isSettings(window) else { return }
            window.close()
            // At launch it is SwiftUI's doing; later, someone asked for settings.
            if Date().timeIntervalSince(launched) > 3 { Task { @MainActor in self?.showSetup() } }
        }
    }

    func showSetup() {
        showingSettings = true
        showMain()
    }

    /// Where Hench's window stands on approvals: in front (Hench active, the window on screen, showing the work rather
    /// than settings), and the approval it shows there, from the work picked. One behind other apps' windows may not
    /// be seen, so the floating panel asks then.
    private var approvalWindow: ApprovalPrompter.Window {
        guard NSApp.isActive, work.isShowing(), !showingSettings else { return ApprovalPrompter.Window() }
        return ApprovalPrompter.Window(inFront: true, shows: work.selected?.pending?.approvalID)
    }

    private var lastPermissionState = ""

    private func refreshPermissions() {
        accessibilityReady = AXIsProcessTrusted()
        screenReady = CGPreflightScreenCaptureAccess()
        let personal = PersonalDataAccess.summary()
        if personal != personalData {
            // Newly allowed: read it now rather than at the next turn of the keeper.
            if personal.unasked.count + personal.refused.count < personalData.unasked.count + personalData.refused.count {
                Task { await HostRuntime.shared.context.readDue(all: true) }
            }
            personalData = personal
        }
        let permissionState = "accessibility=\(accessibilityReady) screenRecording=\(screenReady) "
            + PersonalDataAccess.Kind.allCases.map { "\($0.rawValue.lowercased())=\(!personal.unasked.contains($0) && !personal.refused.contains($0))" }
                .joined(separator: " ") + " fullDiskAccess=\(fullDiskAccess)"
        if permissionState != lastPermissionState { Log.info("Permissions " + permissionState); lastPermissionState = permissionState }
        // The browsers' and Mail's consent changes only when someone answers, so it is read every few seconds, not every one.
        if Date().timeIntervalSince(browsersCheckedAt) > 5, !askingBrowsers, !askingMail, !askingMusic, !askingMessages, !askingNotes {
            browsersCheckedAt = Date()
            (browsersReady, browsersLine) = BrowserAccess.summary()
            (mailReady, mailLine) = AppAccess.mail.summary()
            (musicReady, musicLine) = AppAccess.musicPlayer.summary()
            (messagesReady, messagesLine) = AppAccess.messages.summary()
            (notesReady, notesLine) = AppAccess.notes.summary()
            let fullDisk = FullDiskAccess.granted
            if fullDisk != fullDiskAccess {
                fullDiskAccess = fullDisk
                if fullDisk { Task { await HostRuntime.shared.context.readDue(all: true) } }
            }
        }
    }

    /// Asks macOS for Calendar, Reminders and Contacts, each it hasn't asked about yet.
    func requestPersonalData() {
        guard !askingPersonalData else { return }
        askingPersonalData = true
        Task {
            await PersonalDataAccess.requestUnasked()
            askingPersonalData = false
            refreshPermissions()
        }
    }

    /// Asks macOS to let Hench use Mail, for email.
    func requestMailAccess() {
        guard !askingMail else { return }
        askingMail = true
        Task {
            await AppAccess.mail.request()
            askingMail = false
            browsersCheckedAt = .distantPast
            refreshPermissions()
        }
    }

    /// Asks macOS to let Hench control Messages, for texts.
    func requestMessagesAccess() {
        guard !askingMessages else { return }
        askingMessages = true
        Task {
            await AppAccess.messages.request()
            askingMessages = false
            browsersCheckedAt = .distantPast
            refreshPermissions()
        }
    }

    /// Asks macOS to let Hench control Notes, to note things down.
    func requestNotesAccess() {
        guard !askingNotes else { return }
        askingNotes = true
        Task {
            await AppAccess.notes.request()
            askingNotes = false
            browsersCheckedAt = .distantPast
            refreshPermissions()
        }
    }

    /// Asks macOS to let Hench control their music app.
    func requestMusicAccess() {
        guard !askingMusic else { return }
        askingMusic = true
        Task {
            await AppAccess.musicPlayer.request()
            askingMusic = false
            browsersCheckedAt = .distantPast
            refreshPermissions()
        }
    }

    /// Asks macOS, once per browser, to let Hench use it.
    func requestBrowserAccess() {
        guard !askingBrowsers else { return }
        askingBrowsers = true
        Task {
            await BrowserAccess.request()
            askingBrowsers = false
            browsersCheckedAt = .distantPast
            refreshPermissions()
        }
    }

    func openPrivacySettings(_ section: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + section) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Onboarding

    private let permissionAsking = PermissionAsking()

    /// Shows the steps still to do, if any, once what they depend on is known: the link's state (paired iPhones, iCloud)
    /// when it starts at launch, and the browsers' and Mail's answers.
    func beginOnboardingIfNeeded(all: Bool = false) async {
        if !HostRuntime.shared.linkWaits {
            for _ in 0..<40 where HostRuntime.shared.link == nil && HostRuntime.shared.linkFailure == nil {
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        browsersCheckedAt = .distantPast
        refreshPermissions()
        await checkClaude()
        let steps = all ? OnboardingStep.allCases : onboardingRecord.steps { onboardingDone($0, work) }
        guard !steps.isEmpty else {
            startLink()
            if !accessibilityReady { showSetup() }
            return
        }
        Log.info("Setup: \(steps.map(\.rawValue).joined(separator: ", "))")
        onboardingRecord.started()
        showingSettings = false
        onboarding = OnboardingFlow(steps: steps)
        showMain()
    }

    /// Whether a setup step has nothing left to do.
    func onboardingDone(_ step: OnboardingStep, _ work: WorkLog) -> Bool {
        switch step {
        case .welcome: false
        case .useThisMac: accessibilityReady && screenReady
        case .yourDay: personalData.ready
        case .everything: fullDiskAccess
        case .apps: browsersReady && mailReady && musicReady
        case .away: staysAwake && lidState == .on
        case .iPhone: !linkWaiting && (pairedPhones > 0 || HostRuntime.shared.cloud != nil)
        case .claude: claudeSetup.isReady
        }
    }

    /// Whether Claude Code is installed and signed in (or an API key saved).
    func checkClaude() async {
        if hasClaudeKey { claudeSetup = .apiKey; return }
        let found = await Task.detached { () -> ClaudeSetup in
            guard let path = ClaudeCode.locate() else { return .notInstalled }
            let account = ClaudeCode.account(path)
            return account.signedIn ? .claudeCode(path: path, method: account.method, plan: account.plan) : .notSignedIn(path: path)
        }.value
        // A key saved while it looked.
        if hasClaudeKey { claudeSetup = .apiKey; return }
        if found != claudeSetup { claudeSetup = found }
    }

    /// Installs Claude Code if it isn't on this Mac, then signs in with the person's Claude account: in Terminal, so
    /// they see what runs and can answer it. A .command file opens there without asking macOS for anything.
    func setUpClaudeCode() {
        var lines = ["#!/bin/bash", "# Opened by Hench's setup: Claude Code is how Hench thinks.", "clear"]
        if case .notSignedIn(let path) = claudeSetup {
            lines.append("CLAUDE='\(path.replacingOccurrences(of: "'", with: "'\\''"))'")
        } else {
            lines += [
                "echo 'Installing Claude Code (claude.com/claude-code)…'", "echo",
                "curl -fsSL https://claude.ai/install.sh | bash || { echo; echo \"Claude Code didn't install. Try again from Hench, or see claude.com/claude-code.\"; exit 1; }",
                "CLAUDE=\"$HOME/.local/bin/claude\"",
                "[ -x \"$CLAUDE\" ] || CLAUDE=\"$(command -v claude)\"",
            ]
        }
        lines += [
            "echo", "echo 'Sign in with your Claude account (Claude Pro or Max) in the browser that opens.'", "echo",
            "\"$CLAUDE\" auth login --claudeai && { echo; echo 'Done. Go back to Hench: it noticed.'; }",
        ]
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("Set Up Claude Code.command")
        do {
            try? FileManager.default.removeItem(at: script)
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            tell("Hench couldn't open Terminal", "\(error.localizedDescription). Install Claude Code from claude.com/claude-code, then run claude in Terminal to sign in.")
            return
        }
        Log.info("Setup: setting up Claude Code in Terminal (\(claudeSetup == .notInstalled ? "install and sign in" : "sign in"))")
        NSWorkspace.shared.open(script)
    }

    /// Setup's API key: checked with Anthropic, then kept in the Keychain. The link picks how it thinks when it starts,
    /// so if it's running already, Hench restarts to switch. Nil, or why not.
    func useClaudeKey(_ typed: String) async -> String? {
        let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.looksLikeClaudeKey(key) else { return "That isn't an Anthropic API key: keys start with sk-ant-." }
        if await ClaudeKeyCheck.check(key) == .refused { return "Anthropic didn't accept that key. Check it at console.anthropic.com." }
        do {
            try KeychainHelper.saveClaudeKey(key)
        } catch {
            return "Hench couldn't save the key: \(error.localizedDescription)"
        }
        hasClaudeKey = true
        claudeSetup = .apiKey
        if HostRuntime.shared.link != nil {
            Log.info("Saved a Claude API key; restarting to think with it")
            relaunch()
        } else {
            Log.info("Saved a Claude API key; Hench Link thinks with it when it starts")
        }
        return nil
    }

    /// On to the next step (the current one counts as seen, done or not), or out of setup after the last.
    func onboardingNext() {
        guard var flow = onboarding else { return }
        onboardingRecord.saw(flow.step)
        if flow.step == .iPhone { startLink() }
        guard !flow.isLast else {
            onboarding = nil
            startLink()
            Log.info("Setup finished")
            return
        }
        flow.index += 1
        onboarding = flow
    }

    func onboardingBack() {
        guard var flow = onboarding, flow.index > 0 else { return }
        flow.index -= 1
        onboarding = flow
    }

    /// "Go Through Setup Again" in Settings: every step, done or not.
    func restartOnboarding() {
        Task { await beginOnboardingIfNeeded(all: true) }
    }

    /// Starts the link if it waited for setup (macOS then asks about the local network).
    func startLink() {
        HostRuntime.shared.startLinkNow()
        linkWaiting = HostRuntime.shared.linkWaits
    }

    /// How a permission stands: once macOS has asked, where to turn it on, since a System Settings window that was
    /// already open may not list Hench yet.
    func permissionLine(_ ready: Bool, _ permission: PermissionAsking.Permission, needed: String) -> String {
        if ready { return "Enabled" }
        return askedMacOS(for: permission)
            ? "Turn on Hench in System Settings. Not in the list? Quit System Settings and try again."
            : needed
    }

    func claudeLine(_ work: WorkLog) -> String {
        guard let planner = work.status?.planner else { return "Getting ready…" }
        if planner.available {
            return planner.kind == "claude_api"
                ? "Ready, with your Anthropic API key"
                : "Ready: your own Claude Code on this Mac, signed in with your Claude account. Hench never sees your sign-in"
        }
        return planner.detail ?? "Not ready yet"
    }

    var pairedPhones: Int { HostRuntime.shared.link?.pairing.devices.count ?? 0 }

    var phoneLine: String {
        switch pairedPhones {
        case 0: return HostRuntime.shared.cloud != nil ? "Reaches Hench through your iCloud" : "Pair it so you can text Hench"
        case 1: return "1 iPhone paired"
        default: return "\(pairedPhones) iPhones paired"
        }
    }

    /// Whether macOS has already shown its prompt for `permission`, so asking again opens System Settings instead.
    func askedMacOS(for permission: PermissionAsking.Permission) -> Bool {
        permissionAsking.next(permission) == .openSettings
    }

    /// The first time, macOS's own prompt (it has its own "Open System Settings" button); after that, System Settings.
    func promptAccessibility() {
        defer { refreshPermissions() }
        guard !AXIsProcessTrusted() else { return }
        switch permissionAsking.next(.accessibility) {
        case .macOSPrompts:
            permissionAsking.asked(.accessibility)
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .openSettings:
            openPrivacySettings("Privacy_Accessibility")
        }
    }

    /// The first time, macOS's own prompt (it has its own "Open System Settings" button); after that, System Settings.
    func promptScreenRecording() {
        defer { refreshPermissions() }
        guard !CGPreflightScreenCaptureAccess() else { return }
        switch permissionAsking.next(.screenRecording) {
        case .macOSPrompts:
            permissionAsking.asked(.screenRecording)
            _ = CGRequestScreenCaptureAccess()
        case .openSettings:
            openPrivacySettings("Privacy_ScreenCapture")
        }
    }
}
