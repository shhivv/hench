import XCTest
@testable import Hench

/// Setup asks for every permission on the first run; after that, only for steps added since that aren't done.
final class OnboardingTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "hench.test.onboarding-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testClaudeComesFirst() {
        XCTAssertEqual(OnboardingStep.allCases.prefix(2), [.welcome, .claude], "without Claude, Hench can't answer")
    }

    func testClaudeIsReadyWithClaudeCodeSignedInOrAKey() {
        XCTAssertTrue(ClaudeSetup.claudeCode(path: "/c", method: "claude.ai", plan: "pro").isReady)
        XCTAssertTrue(ClaudeSetup.apiKey.isReady)
        XCTAssertFalse(ClaudeSetup.notSignedIn(path: "/c").isReady, "installed isn't enough")
        XCTAssertFalse(ClaudeSetup.notInstalled.isReady)
        XCTAssertFalse(ClaudeSetup.checking.isReady)
    }

    func testTheApprovalNamesThePlan() {
        XCTAssertEqual(ClaudeSetup.claudeCode(path: "/c", method: "claude.ai", plan: "pro").account, "Claude Pro")
        XCTAssertEqual(ClaudeSetup.claudeCode(path: "/c", method: "claude.ai", plan: "max").account, "Claude Max")
        XCTAssertEqual(ClaudeSetup.claudeCode(path: "/c", method: "claude.ai", plan: nil).account, "your Claude account")
        XCTAssertEqual(ClaudeSetup.claudeCode(path: "/c", method: "console", plan: nil).account, "your Anthropic Console account")
    }

    func testTheFirstRunGoesThroughEveryStepAndTheLinkWaitsForTheIPhoneStep() {
        let onboarding = Onboarding(defaults: defaults, linkRan: false)
        XCTAssertTrue(onboarding.isFirstRun)
        XCTAssertEqual(onboarding.steps { _ in true }, OnboardingStep.allCases, "everything, even what's already allowed")
        XCTAssertFalse(onboarding.linkMayStart, "so macOS asks about the local network at the iPhone step")

        onboarding.started()
        onboarding.saw(.welcome)
        onboarding.saw(.useThisMac)
        // Quit to reopen after Screen Recording: it picks up with what's left.
        XCTAssertFalse(onboarding.isFirstRun)
        XCTAssertEqual(onboarding.steps { $0 == .apps }, [.claude, .yourDay, .everything, .away, .iPhone])
        XCTAssertFalse(onboarding.linkMayStart)

        onboarding.linkStarted()
        XCTAssertTrue(onboarding.linkMayStart, "asked once: from then on the link starts at launch")
    }

    func testAnEarlierInstallSeesOnlyWhatsNewAndNotDone() {
        defaults.set("certificate A", forKey: "AskedMacOSForAccessibility")
        let onboarding = Onboarding(defaults: defaults, linkRan: false)
        XCTAssertTrue(onboarding.isEarlierInstall)
        XCTAssertFalse(onboarding.isFirstRun)
        XCTAssertTrue(onboarding.linkMayStart, "it always started at launch, and macOS has asked already")
        XCTAssertEqual(onboarding.steps { ![.yourDay, .everything].contains($0) }, [.yourDay, .everything], "no welcome")

        onboarding.started()
        onboarding.linkStarted()
        onboarding.saw(.yourDay)
        XCTAssertEqual(onboarding.steps { $0 != .everything }, [.everything], "a step seen isn't shown again, done or not")
        onboarding.saw(.everything)
        XCTAssertEqual(onboarding.steps { _ in false }, [.claude, .useThisMac, .apps, .away, .iPhone], "what's left undone and unseen")
    }

    func testAMacWhereTheLinkHasRunKeepsItRunningFromLaunch() {
        // Set up before onboarding without the asked-for keys, and setup already shown once.
        var onboarding = Onboarding(defaults: defaults, linkRan: true)
        XCTAssertTrue(onboarding.isEarlierInstall)
        XCTAssertEqual(onboarding.steps { $0 != .everything }, [.everything])
        onboarding.started()
        XCTAssertFalse(onboarding.isFirstRun)
        XCTAssertTrue(onboarding.linkMayStart, "macOS asked when it first ran: the iPhone keeps reaching it")
        onboarding.linkRan = false
        XCTAssertFalse(onboarding.linkMayStart, "a new Mac waits for the iPhone step")
    }

    func testAfterEraseItStartsAgainButTheLocalNetworkQuestionIsntAskedTwice() {
        // Erasing keeps what macOS keeps: that it asked for Accessibility, and about the local network.
        defaults.set("certificate A", forKey: "AskedMacOSForAccessibility")
        defaults.set(true, forKey: Onboarding.localNetworkKey)
        let onboarding = Onboarding(defaults: defaults, linkRan: false)
        XCTAssertTrue(onboarding.isFirstRun)
        XCTAssertEqual(onboarding.steps { _ in true }, OnboardingStep.allCases)
        XCTAssertTrue(onboarding.linkMayStart)
    }
}
