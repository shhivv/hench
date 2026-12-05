import HenchBrowser
import HenchLink
import Foundation
import HostEngine
import HenchSDK
import MacScripting
import MCP

/// How the app was started.
enum HostLaunch {
    /// Started by the MCP bridge with `--host`: serve the host without showing windows until the user opens the app.
    nonisolated(unsafe) static var headless = false
}

/// The action host inside the signed app, where macOS grants it the app's permissions. Planners reach it through
/// `Hench mcp`, which relays to its socket; only code signed by the app's own team may connect.
@MainActor
final class HostRuntime {
    static let shared = HostRuntime()

    private(set) var server: HenchServer?
    private(set) var host: ActionHost?
    /// The iPhone app's link to this Mac.
    private(set) var link: LinkCoordinator?
    /// Why the link is not running, when it failed to start.
    private(set) var linkFailure: String?
    /// Hench Cloud: iPhones on the person's Apple ID reach Hench through their own iCloud.
    private(set) var cloud: CloudSync?
    /// Why Hench Cloud is off, when it is (this copy of Hench is not signed for iCloud).
    private(set) var cloudOff: String?
    /// Hench texts first: new mail worth it, and follow-ups it set.
    private(set) var proactive: ProactiveEngine?
    /// The follow-ups Hench set (the `follow_up` operation), which the proactive engine sends when due.
    private let followUps = FollowUpStore()
    /// What Hench has seen on this Mac (calendar, reminders, contacts, what's been opened), kept current in
    /// ~/Hench/context: each message to the planner says what's going on, and `recall` searches it.
    let context = ContextKeeper(home: HenchHome(), log: { Log.info($0) })
    /// What Hench asks of the person's iPhone (the `iphone_*` operations), through the link and Hench Cloud.
    private let phone = PhoneActions()
    /// Keeps this computer awake for Hench: plugged in, always ("Stay awake while plugged in"); on battery, while it works.
    let stayAwake = StayAwake()
    /// "Keep working with the lid closed": its root helper keeps the computer awake when the lid closes.
    let lidAwake = LidAwake(keeper: LidHelperClient.shared)
    /// Signing in to sites in Hench's browser from the iPhone (the `request_sign_in` operation), while the person's work
    /// runs; the browser needs no screen, so it works while the computer is locked.
    private let signIns = SignInRelay(filling: BrowserSignIn())
    private var prompter: ApprovalPrompter?
    /// Why the host is not serving, when it failed to start.
    private(set) var failure: String?
    /// The host whose link waits for setup's iPhone step (a first run), so macOS asks about the local network there.
    private var waitingHost: ActionHost?
    var linkWaits: Bool { waitingHost != nil }
    /// Told once the link is up, so Hench's window can follow the conversation.
    var linkStarted: (LinkCoordinator) -> Void = { _ in }
    /// Where Hench's window stands on approvals, so the floating panel doesn't ask what the window already does.
    var approvalWindow: () -> ApprovalPrompter.Window = { ApprovalPrompter.Window() }

    func start() {
        guard server == nil, host == nil else { return }
        HostSetup.prepareMainThread()
        let host = ActionHost()
        HostSetup.install(on: host)
        // Before the server lists the operations as tools.
        FollowUpOperation.register(host.operations, store: followUps)
        MorningBriefOperation.register(host.operations)
        PhoneOperations.register(host.operations, actions: phone)
        UnlockOperation.register(host.operations, screen: host.screen)
        BrowserChoiceOperation.register(host.operations)
        CardOperation.register(host.operations)
        RecallOperation.register(host.operations, store: context.store)
        let people = context.store
        MessagesOperations.register(host.operations, names: { ContactNames(people.current(.person)) })
        NotesOperations.register(host.operations)
        ConnectorGate.register(host.operations)
        if let executable = Bundle.main.executableURL {
            CodeOperation.register(host.operations, runner: .process(executable))
        }
        // Hench's own browser, made on first use: the web with no screen and nobody looking.
        BrowserOperations.register(host.operations, phoneSignIn: signIns.offered)
        SignInOperation.register(host.operations, relay: signIns)
        self.host = host
        Task {
            await host.start()
            let prompter = ApprovalPrompter(host: host, window: { self.approvalWindow() })
            prompter.start()
            self.prompter = prompter
            // The person at this Mac (or their paired phone) answers risky actions, so they ask instead of failing.
            let server = HenchServer(host: host, asksForRisks: true, approvalTimeout: 300)
            do {
                try server.listen(path: UnixSocketServer.defaultPath, policy: .sameTeam())
                self.server = server
                Log.info("action host listening on \(UnixSocketServer.defaultPath)")
            } catch {
                self.failure = "\(error)"
                Log.info("action host could not listen on \(UnixSocketServer.defaultPath): \(error)")
            }
            if Onboarding().linkMayStart || HostLaunch.headless {
                await self.startLink(host)
            } else {
                self.waitingHost = host
                Log.info("Hench Link waits for setup's iPhone step")
            }
        }
    }

    /// Starts the link that waited for setup.
    func startLinkNow() {
        guard let host = waitingHost else { return }
        waitingHost = nil
        Task { await startLink(host) }
    }

    /// Hench Link: paired iPhones talk to Hench, which thinks with the Claude API when a key is saved
    /// (`Hench claude-key set`) and otherwise with the person's Claude Code; both act through this host's socket.
    private func startLink(_ host: ActionHost) async {
        guard let executable = Bundle.main.executablePath else { return }
        do {
            let identity = try LinkIdentity.loadOrCreate()
            let directory = HostPaths.supportDirectory.appendingPathComponent("Link", isDirectory: true)
            let link: LinkCoordinator
            if KeychainHelper.claudeKey() != nil {
                let harness = ClaudeAPIHarness(endpoint: .anthropic(apiKey: { KeychainHelper.claudeKey() }),
                                               directory: directory.appendingPathComponent("planner-api", isDirectory: true))
                link = LinkCoordinator(host: host, identity: identity, directory: directory, version: HenchServer.version, harness: harness,
                                       phone: phone, stayAwake: stayAwake, browserPicture: Self.browserPicture, signIns: signIns,
                                       context: context)
                Log.info("Hench Link thinks with the Claude API")
            } else {
                link = LinkCoordinator(host: host, identity: identity, directory: directory, henchExecutable: executable, version: HenchServer.version,
                                       phone: phone, stayAwake: stayAwake, browserPicture: Self.browserPicture, signIns: signIns,
                                       context: context)
            }
            await link.start()
            Onboarding().linkStarted()
            stayAwake.start()
            // Before it holds or releases anything, a helper left from before an update is replaced (in the background:
            // an old one can take a while to answer).
            Task {
                await LidHelperClient.shared.restartIfStale()
                self.lidAwake.start()
            }
            await context.start()
            self.link = link
            linkStarted(link)
            Log.info("Hench Link listening for iPhones")
            await startCloud(link, directory: directory.appendingPathComponent("Cloud", isDirectory: true))
            // Hench texts first: it watches the inboxes (only while Mail runs and Hench may control it) and sends
            // follow-ups when they come due.
            let proactive = ProactiveEngine(coordinator: link, followUps: followUps, mail: WatchedMail(MailWatcher(mail: MailApp())))
            await proactive.start()
            self.proactive = proactive
        } catch {
            linkFailure = "\(error)"
            Log.info("Hench Link could not start: \(error)")
        }
    }

    /// The live view's picture of Hench's browser, while the work is there.
    nonisolated static let browserPicture: BrowserPicture = { maxSide, quality in
        await HenchBrowser.shared.picture(maxSide: maxSide, quality: quality)
    }

    /// Hench Cloud runs only in this, the app's own process, and only when the app is signed with the iCloud
    /// entitlement: CloudKit ends a process that uses it without one.
    private func startCloud(_ link: LinkCoordinator, directory: URL) async {
        if let reason = CloudEntitlement.missing {
            cloudOff = reason
            Log.info("Hench Cloud is off: \(reason)")
            return
        }
        let cloud = CloudSync(coordinator: link, store: CloudKitStore(directory: directory), directory: directory)
        await cloud.start()
        self.cloud = cloud
        Log.info("Hench Cloud is on: iPhones on this Apple ID can reach Hench through iCloud")
    }

    /// "Erase everything": deletes Hench's copy in this iCloud first (phones drop theirs when they see it gone), stops
    /// Hench, and asks the next launch to erase the rest (`finishErase`): the conversation and its history, paired
    /// phones, what Hench remembers and the files it saved, Claude Code's transcripts of Hench's sessions, and Hench's
    /// settings. When iCloud can't be reached it throws and changes nothing. The caller then relaunches the app.
    func eraseEverything() async throws {
        if let cloud {
            do {
                try await cloud.eraseAll()
            } catch {
                await cloud.start()
                throw error
            }
        }
        await stop()
        try HenchErase.request(support: HostPaths.supportDirectory)
        Log.info("Erased Hench's copy in iCloud; the rest goes at the next launch")
    }

    /// Carries out an erase the last run asked for. Called first thing at launch, before anything opens a file.
    nonisolated static func finishErase() -> Bool {
        let linkDirectory = HostPaths.supportDirectory.appendingPathComponent("Link", isDirectory: true)
        return HenchErase.finishIfRequested(support: HostPaths.supportDirectory, home: HenchHome().root,
                                           plannerDirectories: [linkDirectory.appendingPathComponent("planner", isDirectory: true)],
                                           defaultsDomains: [HostConfig.domain] + HostConfig.legacyDomains,
                                           keepingDefaults: Set(PermissionAsking.keys + [Onboarding.localNetworkKey]))
    }

    func stop() async {
        await proactive?.stop()
        await cloud?.stop()
        await link?.stop()
        stayAwake.stop()
        await lidAwake.stop()
        await context.stop()
        prompter?.stop()
        await server?.shutdown()
        server = nil
    }
}
