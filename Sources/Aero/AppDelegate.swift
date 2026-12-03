import AeroLink
import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    private var hotkeyManager: HotkeyManager?
    private var didStart = false
    private var mainWindow: NSWindow?
    private var permissionTimer: Timer?
    private var apiKey: String?
    private var codexCredentials: CodexCredentials?
    private var codexSignIn: UUID?
    let chat = ChatController()
    lazy var benchmark = Benchmark(chat: chat)
    @Published var accessibilityReady = false
    @Published var shortcutReady = false
    @Published var screenReady = false
    /// Every installed browser lets Aero send it Apple Events, and how that stands, in a line.
    @Published var browsersReady = false
    @Published var browsersLine = ""
    @Published var askingBrowsers = false
    private var browsersCheckedAt = Date.distantPast
    /// Aero may control Mail, which holds the person's email, and how that stands, in a line.
    @Published var mailReady = false
    @Published var mailLine = ""
    @Published var askingMail = false
    @Published var keyReady = false
    @Published var codexAccount: String?
    @Published var codexSigningIn = false
    /// The main window shows settings in place of the thread pane.
    @Published var showingSettings = false
    /// "Allow iPhones on my Apple ID": iPhones signed in to the same Apple ID reach Aero through iCloud.
    @Published var allowsCloudPhones = UserDefaults.standard.object(forKey: CloudSync.allowsPhonesKey) as? Bool ?? true
    /// "Text me first": Aero texts when something is worth it (new mail that needs them, its own follow-ups).
    @Published var textsFirst = UserDefaults.standard.object(forKey: ProactiveEngine.textsFirstKey) as? Bool ?? true
    var codexReady: Bool { codexAccount != nil }
    var isReady: Bool { accessibilityReady && keyReady && codexReady }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Log.info("applicationWillFinishLaunching")
        // Started by the bridge: no Dock icon and no windows until the user opens the app.
        if HostLaunch.headless { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("applicationDidFinishLaunching — starting services")
        guard !didStart else { return }
        didStart = true
        HostRuntime.shared.start()
        // CloudKit's pushes tell Aero Cloud a phone left a command. Only a copy signed for iCloud can receive them.
        if CloudEntitlement.missing == nil { NSApp.registerForRemoteNotifications() }

        hotkeyManager = HotkeyManager { [weak self] in
            self?.handleHotkey()
        }
        chat.credentials = { [weak self] in
            guard let self, AXIsProcessTrusted(), let apiKey = self.apiKey, let codex = self.codexCredentials else { return nil }
            return (apiKey, codex)
        }
        chat.onTaskFinished = { [weak self] in self?.showMain() }
        chat.onSetupNeeded = { [weak self] in self?.showSetup() }
        chat.catalog.refresh()
        if !HostLaunch.headless { showMain() }
        closeEmptySettingsWindow()
        refreshPermissions()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
        // Read once, outside hotkey handling: a Keychain prompt can steal app focus.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.apiKey = KeychainHelper.getAPIKey()
            self.keyReady = self.apiKey != nil
            if let tokens = KeychainHelper.getCodexTokens() { self.useCodex(tokens) }
            KeychainHelper.removeComposioKey()
            if !self.isReady, !HostLaunch.headless { self.showSetup() }
        }

        Log.info("setup done")
    }

    // MARK: - iCloud pushes

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Log.info("Registered for iCloud pushes")
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Aero Cloud still works without pushes, fetching every 10 seconds.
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

    var textsFirstLine: String {
        textsFirst ? "Aero texts you when something needs you, like an email" : "Off: Aero texts first only for reminders you ask for"
    }

    /// What the setting means now, in a line.
    var cloudPhonesLine: String {
        if HostRuntime.shared.cloudOff != nil { return "Not available: this copy of Aero isn't signed for iCloud" }
        return allowsCloudPhones ? "Your iPhone reaches Aero through your iCloud, from anywhere" : "Off: your iPhone reaches Aero only on this network"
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
            window.title = "Aero"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = .black
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MainView(chat: chat, store: chat.store, setup: self))
            window.setFrameAutosaveName("AeroMain")
            if !window.setFrameUsingName("AeroMain") { window.center() }
            mainWindow = window
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// SwiftUI opens the app's one scene, an empty Settings window, at launch on recent macOS; Aero's settings are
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

    private var lastPermissionState = ""

    private func refreshPermissions() {
        accessibilityReady = AXIsProcessTrusted()
        screenReady = CGPreflightScreenCaptureAccess()
        let permissionState = "accessibility=\(accessibilityReady) screenRecording=\(screenReady)"
        if permissionState != lastPermissionState { Log.info("Permissions " + permissionState); lastPermissionState = permissionState }
        if accessibilityReady && hotkeyManager?.isRunning == false { hotkeyManager?.start() }
        if !accessibilityReady && hotkeyManager?.isRunning == true { hotkeyManager?.stop() }
        shortcutReady = hotkeyManager?.isRunning == true
        // The browsers' and Mail's consent changes only when someone answers, so it is read every few seconds, not every one.
        if Date().timeIntervalSince(browsersCheckedAt) > 5, !askingBrowsers, !askingMail {
            browsersCheckedAt = Date()
            (browsersReady, browsersLine) = BrowserAccess.summary()
            (mailReady, mailLine) = MailAccess.summary()
        }
    }

    /// Asks macOS to let Aero use Mail, for email.
    func requestMailAccess() {
        guard !askingMail else { return }
        askingMail = true
        Task {
            await MailAccess.request()
            askingMail = false
            browsersCheckedAt = .distantPast
            refreshPermissions()
        }
    }

    /// Asks macOS, once per browser, to let Aero use it.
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

    // MARK: - Hotkey

    /// Opens a new thread with the app that was in front already mentioned.
    @objc func handleHotkey() {
        Log.info("Hotkey fired")
        let front = NSWorkspace.shared.frontmostApplication
        let app = front.flatMap { app -> ChatApp? in
            guard let id = app.bundleIdentifier, !AppTarget.ignoredBundles.contains(id) else { return nil }
            return ChatApp(name: app.localizedName ?? id, bundleID: id)
        }
        Log.info("Hotkey thread app=\(app?.bundleID ?? "none")")
        chat.newThread(app: app)
        showMain()
    }

    // MARK: - Onboarding

    @objc func promptAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) { openPrivacySettings("Privacy_Accessibility") }
        refreshPermissions()
    }

    func promptScreenRecording() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if !CGPreflightScreenCaptureAccess() { openPrivacySettings("Privacy_ScreenCapture") }
        refreshPermissions()
    }

    private func useCodex(_ tokens: CodexTokens) {
        let signIn = UUID()
        codexSignIn = signIn
        // A dead refresh token signs out only the sign-in it belongs to, and the UI follows.
        let credentials = CodexCredentials(tokens: tokens, forget: { [weak self] in
            Task { @MainActor in
                guard let self, self.codexSignIn == signIn else { return }
                Log.info("ChatGPT sign-in expired; signed out")
                self.signOutOfChatGPT()
            }
        })
        codexCredentials = credentials
        codexAccount = tokens.email ?? "ChatGPT account"
        Task {
            do {
                let models = try await CodexClient(credentials: credentials).availableModels()
                Log.info("ChatGPT plan models: \(models.joined(separator: ", "))")
                if !models.isEmpty, !models.contains(CodexClient.strongModel) {
                    Log.info("Planner model \(CodexClient.strongModel) is not in this plan's model list")
                }
            } catch { Log.info("ChatGPT model list failed: \(error.localizedDescription)") }
        }
    }

    func signInWithChatGPT() {
        guard !codexSigningIn else { return }
        codexSigningIn = true
        Task {
            defer { codexSigningIn = false }
            do {
                let tokens = try await CodexAuth.signIn(previous: KeychainHelper.getCodexTokens())
                try KeychainHelper.saveCodexTokens(tokens)
                useCodex(tokens)
                Log.info("ChatGPT sign-in succeeded")
                showSetup()
            } catch is CancellationError {
            } catch {
                Log.info("ChatGPT sign-in failed")
                let failure = NSAlert()
                failure.messageText = "Could not sign in with ChatGPT"
                failure.informativeText = error.localizedDescription
                NSApp.activate(ignoringOtherApps: true)
                failure.runModal()
            }
        }
    }

    func signOutOfChatGPT() {
        KeychainHelper.deleteCodexTokens()
        codexCredentials = nil
        codexSignIn = nil
        codexAccount = nil
    }

    @objc func promptAPIKey() {
        let alert = NSAlert()
        alert.messageText = "Enter API Key"
        alert.informativeText = "Jev API key (TypeSafe), stored in macOS Keychain. Jev finds the control for each step: the step, observed accessibility text, and recent action results are sent to TypeSafe. Screenshots and OCR processing stay on this Mac."
        alert.alertStyle = .informational

        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "apikey_..."
        if let existing = apiKey { field.stringValue = existing }
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let k = field.stringValue.trimmingCharacters(in: .whitespaces)
            if !k.isEmpty {
                do {
                    try KeychainHelper.saveAPIKey(k)
                    apiKey = k
                    keyReady = true
                }
                catch {
                    let failure = NSAlert()
                    failure.messageText = "Could not save API key"
                    failure.informativeText = error.localizedDescription
                    failure.runModal()
                }
            }
        }
    }
}
