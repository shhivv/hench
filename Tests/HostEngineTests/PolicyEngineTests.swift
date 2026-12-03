import Foundation
import HostKit
import XCTest
@testable import HostEngine

final class PolicyEngineTests: XCTestCase {
    static let apps: [Int32: PolicyTarget] = [
        10: PolicyTarget(bundleID: "com.apple.TextEdit", pid: 10, name: "TextEdit"),
        11: PolicyTarget(bundleID: "com.apple.Terminal", pid: 11, name: "Terminal"),
        12: PolicyTarget(bundleID: "com.apple.mail", pid: 12, name: "Mail"),
        13: PolicyTarget(bundleID: nil, pid: 13, name: "SecurityAgent"),
        14: PolicyTarget(bundleID: "com.apple.Passwords", pid: 14, name: "Passwords"),
        15: PolicyTarget(bundleID: "com.apple.systempreferences", pid: 15, name: "System Settings"),
        16: PolicyTarget(bundleID: "com.microsoft.Word", pid: 16, name: "Microsoft Word"),
        17: PolicyTarget(bundleID: "dev.warp.Warp-Stable", pid: 17, name: "Warp"),
        18: PolicyTarget(bundleID: nil, pid: 18, name: "helper"),
    ]

    private func engine(_ configure: (inout HostConfig) -> Void = { _ in }) -> PolicyEngine {
        var config = HostConfig()
        configure(&config)
        let own = ProcessInfo.processInfo.processIdentifier
        return PolicyEngine(config: config) { pid in
            pid == own ? PolicyTarget(bundleID: "com.example.innocent", pid: pid, name: "xctest") : Self.apps[pid]
        }
    }

    private func request(_ opClass: OpClass, pid: Int32? = 10, op: String = "act", label: String? = nil,
                         allowed: Set<RiskCategory> = [], caller: Caller = .local, paths: [String] = []) -> PolicyRequest {
        PolicyRequest(op: op, opClass: opClass, args: ["element": "ax_3"], target: pid.map { PolicyTarget(pid: $0) },
                      elementLabel: label, elementGuard: "guard-1", paths: paths, allowedRisks: allowed, caller: caller)
    }

    private func code(_ decision: PolicyDecision) -> HostError.Code? {
        if case .deny(_, let code) = decision { return code }
        return nil
    }

    // MARK: Protected targets

    func testProtectedAppsRefuseEveryOperationButObserving() {
        let engine = engine()
        let acting: [OpClass] = [.act, .rawInput, .script, .appLifecycle, .data, .shell]
        for pid: Int32 in [11, 13, 15, 17] {
            for opClass in acting {
                XCTAssertEqual(code(engine.evaluate(request(opClass, pid: pid))), .protectedTarget, "pid \(pid) \(opClass)")
            }
            XCTAssertEqual(engine.evaluate(request(.observe, pid: pid)), .allow, "observe pid \(pid)")
        }
    }

    func testSecretStoresCannotEvenBeObserved() {
        let engine = engine()
        XCTAssertEqual(code(engine.evaluate(request(.observe, pid: 14))), .protectedTarget)
        let keychain = PolicyRequest(op: "observe", opClass: .observe, target: PolicyTarget(bundleID: "com.apple.keychainaccess"))
        XCTAssertEqual(code(engine.evaluate(keychain)), .protectedTarget)
    }

    func testEveryRequiredProtectedAppIsCovered() {
        let engine = engine()
        let required = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
                        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.getaero.app", "com.aero.app", "com.thirdhand.app",
                        "com.apple.SecurityAgent", "com.apple.loginwindow", "com.apple.UserNotificationCenter", "com.apple.coreautha",
                        "com.apple.keychainaccess", "com.apple.Passwords", "com.apple.systempreferences",
                        "com.apple.settings.PrivacySecurity.extension"]
        for bundleID in required {
            let request = PolicyRequest(op: "act", opClass: .act, target: PolicyTarget(bundleID: bundleID))
            XCTAssertEqual(code(engine.evaluate(request)), .protectedTarget, bundleID)
        }
        for name in ["loginwindow", "coreautha", "UserNotificationCenter", "aero-sdk"] {
            let request = PolicyRequest(op: "act", opClass: .act, target: PolicyTarget(name: name))
            XCTAssertEqual(code(engine.evaluate(request)), .protectedTarget, name)
        }
    }

    func testTheProtectedListIsData() {
        var config = HostConfig()
        config.allowedApps = []
        let custom = PolicyEngine(config: config, protectedTargets: [ProtectedTarget(name: "TextEdit", bundleIDs: ["com.apple.TextEdit"], reason: "test")]) {
            Self.apps[$0]
        }
        XCTAssertEqual(code(custom.evaluate(request(.act, pid: 10))), .protectedTarget)
        XCTAssertEqual(custom.evaluate(request(.act, pid: 11)), .allow)
    }

    func testTheHostNeverDrivesItself() {
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertEqual(code(engine().evaluate(request(.act, pid: own))), .protectedTarget)
        XCTAssertEqual(engine().evaluate(request(.observe, pid: own)), .allow)
    }

    func testAClaimedBundleIDCannotMaskTheRealProcess() {
        let masked = PolicyRequest(op: "act", opClass: .act, target: PolicyTarget(bundleID: "com.apple.TextEdit", pid: 11))
        XCTAssertEqual(code(engine().evaluate(masked)), .invalidArguments)
        let named = PolicyRequest(op: "act", opClass: .act, target: PolicyTarget(pid: 11, name: "TextEdit"))
        XCTAssertEqual(code(engine().evaluate(named)), .protectedTarget)
    }

    func testUnknownPidsFailClosed() {
        XCTAssertEqual(code(engine().evaluate(request(.act, pid: 999))), .targetUnavailable)
    }

    // MARK: Administrator lists

    func testDeniedAppsAreRefusedEvenForObserving() {
        let engine = engine { $0.deniedApps = ["com.apple.mail"] }
        XCTAssertEqual(code(engine.evaluate(request(.observe, pid: 12))), .policyDenied)
        XCTAssertEqual(engine.evaluate(request(.act, pid: 10)), .allow)
    }

    func testAllowedAppsLimitTargetsAndSupportPrefixes() {
        let engine = engine {
            $0.allowedApps = ["com.apple.TextEdit", "com.microsoft.*", "com.apple.mail"]
            $0.deniedApps = ["com.apple.mail"]
        }
        XCTAssertEqual(engine.evaluate(request(.act, pid: 10)), .allow)
        XCTAssertEqual(engine.evaluate(request(.act, pid: 16)), .allow)
        XCTAssertEqual(code(engine.evaluate(request(.act, pid: 12))), .policyDenied, "the denied list wins")
        XCTAssertEqual(code(engine.evaluate(request(.act, pid: 18))), .policyDenied, "no bundle id, not allowed")
        XCTAssertEqual(code(engine.evaluate(request(.act, pid: 11))), .protectedTarget, "allow lists cannot unprotect")
    }

    // MARK: Op-class switches

    func testRawInputIsOffForRemoteCallersByDefault() {
        let engine = engine()
        XCTAssertEqual(engine.evaluate(request(.rawInput, caller: .local)), .allow)
        XCTAssertEqual(code(engine.evaluate(request(.rawInput, caller: Caller(.remote, name: "phone")))), .policyDenied)
        let open = self.engine { $0.rawInputToolsEnabled = CallerSwitch(true) }
        XCTAssertEqual(open.evaluate(request(.rawInput, caller: .remote)), .allow)
    }

    func testShellAndScriptingSwitches() {
        let off = engine { $0.shellEnabled = false; $0.scriptingEnabled = false }
        XCTAssertEqual(code(off.evaluate(request(.shell, pid: nil, op: "shell"))), .policyDenied)
        XCTAssertEqual(code(off.evaluate(request(.script, op: "script_run"))), .policyDenied)
        XCTAssertEqual(engine().evaluate(request(.shell, pid: nil, op: "shell")), .allow)
    }

    func testOperationsMustNameWhatTheyTouch() {
        XCTAssertEqual(code(engine().evaluate(request(.act, pid: nil))), .invalidArguments)
        XCTAssertEqual(code(engine().evaluate(request(.fileWrite, pid: nil, op: "file_write"))), .invalidArguments)
    }

    // MARK: Files

    func testFileWritesStayInsideTheRoots() throws {
        let dir = TemporaryDirectory("roots")
        defer { dir.remove() }
        let engine = engine { $0.fileWriteRoots = [dir.url.path] }
        func write(_ path: String) -> PolicyDecision { engine.evaluate(request(.fileWrite, pid: nil, op: "file_write", paths: [path])) }
        XCTAssertEqual(write(dir.path("a/b.txt").path), .allow)
        XCTAssertEqual(code(write(dir.url.path + "/../escape.txt")), .policyDenied)
        XCTAssertEqual(code(write(dir.url.path + "-sibling/x.txt")), .policyDenied)
        XCTAssertEqual(code(write("/etc/hosts")), .policyDenied)
    }

    func testSymlinkedRootsAreResolved() {
        // /tmp is a symlink to /private/tmp.
        let engine = engine { $0.fileWriteRoots = ["/tmp"] }
        XCTAssertEqual(engine.evaluate(request(.fileWrite, pid: nil, op: "file_write", paths: ["/private/tmp/x.txt"])), .allow)
    }

    func testProtectedPathsWinOverRoots() {
        let engine = engine { $0.fileWriteRoots = ["~"] }
        let audit = HostPaths.audit.appendingPathComponent("audit-2026-01-01.jsonl").path
        XCTAssertEqual(code(engine.evaluate(request(.fileWrite, pid: nil, op: "file_write", paths: [audit]))), .protectedTarget)
        XCTAssertEqual(code(engine.evaluate(request(.fileWrite, pid: nil, op: "file_write", paths: ["~/Library/LaunchAgents/x.plist"]))), .protectedTarget)
        XCTAssertEqual(code(engine.evaluate(request(.fileRead, pid: nil, op: "file_read", paths: ["~/.ssh/id_ed25519"]))), .protectedTarget)
        XCTAssertEqual(engine.evaluate(request(.fileRead, pid: nil, op: "file_read", paths: ["~/Library/LaunchAgents/x.plist"])), .allow)
    }

    // MARK: Risks and approvals

    func testRiskyLabelsNeedTheTaskToAllowTheRisk() {
        let engine = engine()
        let denied = engine.evaluate(request(.act, label: "Delete Message"))
        XCTAssertEqual(code(denied), .riskNotAllowed)
        XCTAssertEqual(engine.evaluate(request(.act, label: "Delete Message", allowed: [.delete])), .allow)
        XCTAssertEqual(code(engine.evaluate(request(.act, label: "Delete and Send", allowed: [.delete]))), .riskNotAllowed)
        XCTAssertEqual(engine.evaluate(request(.act, label: "Deleted items")), .allow, "whole words only")
        XCTAssertEqual(engine.evaluate(request(.observe, label: "Delete Message")), .allow, "observing is not risky")
    }

    func testReasonsNeverEchoTheScreenLabel() {
        guard case .deny(let reason, _) = engine().evaluate(request(.act, label: "Delete account hunter2")) else { return XCTFail() }
        XCTAssertFalse(reason.contains("hunter2"))
    }

    func testOpNamesAndShortcutsCarryRisks() throws {
        let engine = engine()
        XCTAssertEqual(code(engine.evaluate(request(.appLifecycle, op: "app_quit"))), .riskNotAllowed)
        XCTAssertEqual(engine.evaluate(request(.appLifecycle, op: "app_quit", allowed: [.close])), .allow)
        var press = request(.rawInput, op: "press")
        press.chord = try KeyChord(parsing: "MOD+Q")
        XCTAssertEqual(code(engine.evaluate(press)), .riskNotAllowed)
        press.chord = try KeyChord(parsing: "MOD+S")
        XCTAssertEqual(engine.evaluate(press), .allow)
        var routed = request(.act)
        routed.risks = [.purchase]
        XCTAssertEqual(code(engine.evaluate(routed)), .riskNotAllowed)
    }

    func testAnActionWhoseEffectCantBeSeenAlwaysNeedsApproval() {
        let engine = engine()
        var shortcut = PolicyRequest(op: "iphone_open", opClass: .script, args: ["url": "shortcuts://run-shortcut?name=Morning"],
                                     target: PolicyTarget(name: "Shortcuts"), allowedRisks: Set(RiskCategory.allCases))
        XCTAssertEqual(engine.evaluate(shortcut), .allow, "naming no risk, it goes through")
        shortcut.opaque = true
        let pending = engine.evaluate(shortcut)
        guard case .needsApproval(_, let hash) = pending else { return XCTFail("\(pending)") }
        shortcut.approvedActionHash = hash
        XCTAssertEqual(engine.evaluate(shortcut), .allow, "once approved, this exact action")
        shortcut.args = ["url": "shortcuts://run-shortcut?name=Other"]
        XCTAssertEqual(engine.evaluate(shortcut).name, "needs_approval", "the approval doesn't carry over to another")
    }

    func testConfiguredRisksNeedApprovalEvenWhenAllowed() {
        let engine = engine { $0.approvalRequiredRisks = [.send] }
        let pending = engine.evaluate(request(.act, label: "Send", allowed: [.send]))
        guard case .needsApproval(_, let hash) = pending else { return XCTFail("\(pending)") }
        XCTAssertEqual(hash, request(.act, label: "Send").actionHashResolved(pid: 10))
        XCTAssertEqual(engine.evaluate(request(.act, label: "Send")).name, "needs_approval", "approval instead of a denial")
        XCTAssertEqual(pending.error?.code, .needsApproval)
        XCTAssertEqual(pending.error?.details?["action_hash"], .string(hash))

        var approved = request(.act, label: "Send")
        approved.approvedActionHash = hash
        XCTAssertEqual(engine.evaluate(approved), .allow)
    }

    func testAnApprovalOnlyUnlocksTheActionItWasFor() {
        let engine = engine { $0.approvalRequiredRisks = [.send] }
        guard case .needsApproval(_, let hash) = engine.evaluate(request(.act, label: "Send")) else { return XCTFail() }
        var other = request(.act, label: "Send")
        other.args = ["element": "ax_4"]
        other.approvedActionHash = hash
        XCTAssertEqual(engine.evaluate(other).name, "needs_approval")
        var otherApp = request(.act, pid: 12, label: "Send")
        otherApp.approvedActionHash = hash
        XCTAssertEqual(engine.evaluate(otherApp).name, "needs_approval")
    }

    func testAnApprovalNeverUnlocksADeniedAction() {
        let engine = engine { $0.approvalRequiredRisks = [.send] }
        var terminal = request(.act, pid: 11, label: "Send")
        terminal.approvedActionHash = terminal.actionHashResolved(pid: 11)
        XCTAssertEqual(code(engine.evaluate(terminal)), .protectedTarget)
        var mixed = request(.act, label: "Send and Delete")
        mixed.approvedActionHash = mixed.actionHashResolved(pid: 10)
        XCTAssertEqual(code(engine.evaluate(mixed)), .riskNotAllowed, "delete is neither allowed nor approvable")
    }

    // MARK: Action hash

    func testTheActionHashChangesWithEveryField() {
        let base = (op: "act", args: ["element": JSONValue.string("ax_3"), "action": "CLICK", "options": ["count": 1]],
                    target: PolicyTarget(bundleID: "com.apple.mail", pid: 12, windowID: 4), guard: "g1")
        func hash(op: String? = nil, args: [String: JSONValue]? = nil, target: PolicyTarget? = nil, guard: String?? = nil) -> String {
            ActionHash.of(op: op ?? base.op, args: args ?? base.args, target: target ?? base.target, elementGuard: `guard` ?? base.guard)
        }
        let original = hash()
        var variants: [String: String] = [:]
        variants["op"] = hash(op: "act_on")
        variants["arg value"] = hash(args: base.args.merging(["element": "ax_4"]) { $1 })
        variants["arg added"] = hash(args: base.args.merging(["text": ""]) { $1 })
        variants["nested arg"] = hash(args: base.args.merging(["options": ["count": 2]]) { $1 })
        variants["number type"] = hash(args: base.args.merging(["options": ["count": "1"]]) { $1 })
        variants["bundle"] = hash(target: PolicyTarget(bundleID: "com.apple.Notes", pid: 12, windowID: 4))
        variants["pid"] = hash(target: PolicyTarget(bundleID: "com.apple.mail", pid: 13, windowID: 4))
        variants["window"] = hash(target: PolicyTarget(bundleID: "com.apple.mail", pid: 12, windowID: 5))
        variants["guard"] = hash(guard: "g2")
        variants["no guard"] = hash(guard: .some(nil))
        for (field, value) in variants { XCTAssertNotEqual(value, original, field) }
        XCTAssertEqual(Set(variants.values).count, variants.count, "every variant is distinct")

        XCTAssertEqual(original.count, 64)
        // Insertion order and the localised name do not matter.
        let reordered = ActionHash.of(op: "act", args: ["options": ["count": 1], "action": "CLICK", "element": "ax_3"],
                                      target: PolicyTarget(bundleID: "com.apple.mail", pid: 12, name: "Mail", windowID: 4), elementGuard: "g1")
        XCTAssertEqual(reordered, original)
    }
}

private extension PolicyRequest {
    /// The hash the engine computes once it has filled the target in from the fake app table.
    func actionHashResolved(pid: Int32) -> String {
        var copy = self
        copy.target = PolicyEngineTests.apps[pid].map { PolicyTarget(bundleID: $0.bundleID, pid: pid, name: $0.name) }
        return copy.actionHash
    }
}
