import Foundation
import HostKit

/// The stdio process a planner spawns. It relays each line between standard input and output and the host's
/// Unix socket, so the host itself runs inside the signed app, under the app's macOS permissions.
///
/// If nothing is listening it calls `startHost` once and waits, with a bounded backoff, for the socket. If the
/// host goes away mid-session, every request it still owed gets a JSON-RPC error at once, and the next request
/// starts the host again and replays the client's `initialize`, so a legacy session survives a host restart.
/// Nothing here waits without a deadline.
public enum MCPBridge {
    /// Timing of the relay.
    public struct Options: Sendable {
        /// How long to wait for the socket after starting the host.
        public var startTimeout: TimeInterval = 20
        /// The first wait between connection attempts; it doubles up to `maxBackoff`.
        public var initialBackoff: TimeInterval = 0.05
        /// The longest wait between connection attempts.
        public var maxBackoff: TimeInterval = 1
        /// After a failed start, requests fail at once for this long instead of starting the host again.
        public var restartCooldown: TimeInterval = 5
        /// After the planner closes its input, how long to wait for replies still owed.
        public var drainTimeout: TimeInterval = 5

        public init() {}
    }

    /// Relays standard input and output (or the given handles) to the host's socket until input ends.
    public static func run(stdin: FileHandle = .standardInput, stdout: FileHandle = .standardOutput,
                           socketPath: String = UnixSocketServer.defaultPath, options: Options = Options(),
                           startHost: @escaping @Sendable () async throws -> Void) async {
        let client: FileDescriptorTransport
        if stdin.fileDescriptor == STDIN_FILENO, stdout.fileDescriptor == STDOUT_FILENO {
            client = .standardIO()
        } else {
            client = FileDescriptorTransport(readFD: stdin.fileDescriptor, writeFD: stdout.fileDescriptor, ownsDescriptors: false, label: "mcp.bridge")
        }
        await relay(client: client, socketPath: socketPath, options: options, startHost: startHost)
    }

    /// Relays any transport to the host's socket until the transport's input ends.
    public static func relay(client: Transport, socketPath: String, options: Options = Options(),
                             startHost: @escaping @Sendable () async throws -> Void) async {
        await BridgeRelay(client: client, socketPath: socketPath, options: options, startHost: startHost).run()
    }

    /// A `startHost` that opens an app in the background, as `open -g -a <app> --args <arguments>` would.
    /// Its output goes nowhere: the bridge's standard output carries the protocol.
    public static func launchApp(_ app: String, arguments: [String] = ["--host"]) -> @Sendable () async throws -> Void {
        {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-g", "-a", app] + (arguments.isEmpty ? [] : ["--args"] + arguments)
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.standardError
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw HostError(.targetUnavailable, "open -a \(app) exited with status \(process.terminationStatus)")
            }
        }
    }

    /// The reply to a request the host stopped owing when its connection closed.
    static func disconnected(_ id: RequestID) -> JSONRPCMessage {
        .error(id, .internalError(
            "The Third Hand host closed the connection before answering; the request may have partly run. "
                + "If this keeps happening, the host may be refusing this process's code signature.",
            data: ["reason": "host_disconnected"]))
    }

    /// The reply to a request when the host is not running and could not be started.
    static func unavailable(_ id: RequestID, _ detail: String) -> JSONRPCMessage {
        .error(id, .internalError("The Third Hand host is not running and could not be started: \(detail)",
                                  data: ["reason": "host_unavailable"]))
    }
}
