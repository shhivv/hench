import Foundation
import HostKit
import MacSystem

/// Decides whether one operation may run: op-class switches, protected targets, the administrator's
/// allow and deny lists, file roots, then risk gating with out-of-band approval.
public struct PolicyEngine: Sendable {
    public var config: HostConfig
    public var protectedTargets: [ProtectedTarget]
    public var protectedPaths: [ProtectedPath]
    let resolveApp: @Sendable (Int32) -> PolicyTarget?
    let ownPID: Int32

    /// `resolveApp` fills in a target's bundle id and name from its pid; tests pass a fake.
    public init(
        config: HostConfig, protectedTargets: [ProtectedTarget] = ProtectedTarget.defaults, protectedPaths: [ProtectedPath]? = nil,
        resolveApp: @escaping @Sendable (Int32) -> PolicyTarget? = PolicyEngine.runningApp
    ) {
        self.config = config
        self.protectedTargets = protectedTargets
        self.protectedPaths = protectedPaths ?? ProtectedPath.defaults(auditDirectory: config.auditLogDirectory)
        self.resolveApp = resolveApp
        self.ownPID = ProcessInfo.processInfo.processIdentifier
    }

    /// The running app with this pid, from NSWorkspace.
    public static let runningApp: @Sendable (Int32) -> PolicyTarget? = { pid in
        RunningApps.info(pid).map { PolicyTarget(bundleID: $0.bundleID, pid: pid, name: $0.name) }
    }

    /// The decision for one request. Denials come first, so an approval can never unlock a denied action.
    public func evaluate(_ request: PolicyRequest) -> PolicyDecision {
        var request = request
        if let target = request.target {
            switch resolve(target) {
            case .resolved(let resolved): request.target = resolved
            case .denied(let denial): return denial
            }
        }
        if let denial = switchDenial(request) ?? targetDenial(request) ?? pathDenial(request) { return denial }
        return riskDecision(request)
    }

    /// The target with its bundle id and name read from its pid, when the pid is running; otherwise as given.
    public func resolvedTarget(_ target: PolicyTarget) -> PolicyTarget {
        if case .resolved(let resolved) = resolve(target) { return resolved }
        return target
    }

    // MARK: Rules

    private enum Resolution {
        case resolved(PolicyTarget)
        case denied(PolicyDecision)
    }

    /// The pid is the truth: a claimed bundle id or name never stands in for the process actually targeted.
    private func resolve(_ target: PolicyTarget) -> Resolution {
        guard let pid = target.pid else { return .resolved(target) }
        guard let found = resolveApp(pid) else {
            // Unknown targets fail closed: the engine cannot tell whether they are protected.
            return .denied(.deny(reason: "No running app has pid \(pid)", code: .targetUnavailable))
        }
        if let claimed = target.bundleID, claimed.caseInsensitiveCompare(found.bundleID ?? "") != .orderedSame {
            return .denied(.deny(reason: "pid \(pid) is not \(claimed)", code: .invalidArguments))
        }
        var resolved = target
        resolved.bundleID = found.bundleID
        resolved.name = found.name ?? target.name
        return .resolved(resolved)
    }

    private func switchDenial(_ request: PolicyRequest) -> PolicyDecision? {
        switch request.opClass {
        case .rawInput where !config.rawInputToolsEnabled.allows(request.caller):
            return .deny(reason: "Raw input tools are turned off for \(request.caller.kind.rawValue) callers", code: .policyDenied)
        case .script where !config.scriptingEnabled:
            return .deny(reason: "Scripting is turned off", code: .policyDenied)
        case .shell where !config.shellEnabled:
            return .deny(reason: "Shell commands are turned off", code: .policyDenied)
        case .fileRead where request.paths.isEmpty, .fileWrite where request.paths.isEmpty:
            return .deny(reason: "\(request.op) must name the files it touches", code: .invalidArguments)
        case .act where request.target == nil, .rawInput where request.target == nil, .appLifecycle where request.target == nil:
            return .deny(reason: "\(request.op) must name the app it acts on", code: .invalidArguments)
        default:
            return nil
        }
    }

    private func targetDenial(_ request: PolicyRequest) -> PolicyDecision? {
        guard let target = request.target else { return nil }
        let observing = request.opClass == .observe
        if target.pid == ownPID, !observing {
            return .deny(reason: "The host never drives itself", code: .protectedTarget)
        }
        if let rule = protectedTargets.first(where: { $0.matches(target) }), !(observing && rule.allowObserve) {
            return .deny(reason: "\(rule.name) is protected: \(rule.reason)", code: .protectedTarget)
        }
        let bundleID = target.bundleID ?? ""
        if !bundleID.isEmpty, BundlePattern.matchesAny(config.deniedApps, bundleID) {
            return .deny(reason: "\(bundleID) is on the administrator's denied list", code: .policyDenied)
        }
        if !config.allowedApps.isEmpty, bundleID.isEmpty || !BundlePattern.matchesAny(config.allowedApps, bundleID) {
            return .deny(reason: "\(target.label) is not on the administrator's allowed list", code: .policyDenied)
        }
        return nil
    }

    private func pathDenial(_ request: PolicyRequest) -> PolicyDecision? {
        let writing = request.opClass == .fileWrite
        guard writing || request.opClass == .fileRead else { return nil }
        for path in request.paths {
            if let rule = protectedPaths.first(where: { (writing || $0.blocksRead) && HostPaths.contains(root: $0.path, path: path) }) {
                return .deny(reason: "\(path) is protected: \(rule.reason)", code: .protectedTarget)
            }
            if writing, !config.fileWriteRoots.contains(where: { HostPaths.contains(root: $0, path: path) }) {
                return .deny(reason: "\(path) is outside the folders the host may write", code: .policyDenied)
            }
        }
        return nil
    }

    /// Every risk the request carries: from the router, the op's name, the element's label and the chord.
    /// Reading carries none.
    public func risks(of request: PolicyRequest) -> Set<RiskCategory> {
        guard request.opClass != .observe && request.opClass != .fileRead else { return [] }
        var risks = request.risks.union(RiskHints.of(op: request.op))
        if let label = request.elementLabel { risks.formUnion(RiskCategory.of(label: label)) }
        if let chord = request.chord { risks.formUnion(RiskHints.of(chord: chord)) }
        return risks
    }

    private func riskDecision(_ request: PolicyRequest) -> PolicyDecision {
        let risks = self.risks(of: request)
        var needingApproval: [RiskCategory] = []
        // The label is screen content, so reasons name the risk, never the label.
        for risk in risks.sorted(by: { $0.rawValue < $1.rawValue }) {
            if config.approvalRequiredRisks.contains(risk) { needingApproval.append(risk) }
            else if !request.allowedRisks.contains(risk) {
                if request.asksForRisks {
                    needingApproval.append(risk)
                    continue
                }
                return .deny(reason: "This would \(risk.rawValue), and the task does not allow \(risk.rawValue) actions", code: .riskNotAllowed)
            }
        }
        guard !needingApproval.isEmpty || request.opaque else { return .allow }
        let hash = request.actionHash
        if request.approvedActionHash == hash { return .allow }
        guard !needingApproval.isEmpty else {
            return .needsApproval(reason: "What this does can't be checked beforehand, so it needs approval", actionHash: hash)
        }
        let names = needingApproval.map(\.rawValue).joined(separator: ", ")
        return .needsApproval(reason: "Actions that \(names) need approval", actionHash: hash)
    }
}
