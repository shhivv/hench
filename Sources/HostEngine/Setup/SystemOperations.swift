import Foundation
import HostKit
import MacSystem

/// Operations about the host itself.
enum SystemOperations {
    static func register(on host: ActionHost) {
        host.operations.register(OperationSpec(
            name: "host_status", title: "Host status",
            description: "What the host can do on this Mac: macOS version, permissions granted to the host, private APIs resolved, settings and their sources, the kill switch.",
            inputSchema: Schema.object([:]), opClass: .observe, group: .system, readOnly: true, idempotent: true
        )) { [weak host] _, _ in
            OperationResult(host?.statusReport() ?? [:])
        }
    }
}
