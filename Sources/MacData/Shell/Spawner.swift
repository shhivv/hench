import Darwin
import Foundation
import HostKit

/// Starts child processes with `posix_spawn`, each leading its own process group (or session, for a pty),
/// so the host can signal everything a command started at once. Only the descriptors named here reach the
/// child (`POSIX_SPAWN_CLOEXEC_DEFAULT`), and signals start at their defaults with none blocked.
enum Spawner {
    enum Descriptor {
        /// Duplicate a descriptor the host holds onto `to`.
        case dup(Int32, to: Int32)
        /// Open a path in the child onto `to`. Opening a pty's terminal in a new session makes it the
        /// controlling terminal.
        case open(String, flags: Int32, to: Int32)
    }

    struct Request {
        var executable: String
        var argv: [String]
        var environment: [String: String]
        var cwd: String?
        var descriptors: [Descriptor]
        /// A new session (for a pty) rather than just a new process group.
        var newSession = false
    }

    /// The child's pid, which is also its process group id.
    static func spawn(_ request: Request) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        flags |= request.newSession ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        sigdelset(&defaultSignals, SIGKILL)
        sigdelset(&defaultSignals, SIGSTOP)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for descriptor in request.descriptors {
            switch descriptor {
            case .dup(let fd, let target): posix_spawn_file_actions_adddup2(&actions, fd, target)
            case .open(let path, let openFlags, let target): posix_spawn_file_actions_addopen(&actions, target, path, openFlags, 0o600)
            }
        }
        if let cwd = request.cwd {
            if #available(macOS 26.0, *) {
                posix_spawn_file_actions_addchdir(&actions, cwd)
            } else {
                posix_spawn_file_actions_addchdir_np(&actions, cwd)
            }
        }

        let argv = request.argv.map { strdup($0) } + [nil]
        let envp = request.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, request.executable, &actions, &attributes, argv, envp)
        guard status == 0 else {
            throw POSIXFailure.error(status, "Could not start \(URL(fileURLWithPath: request.executable).lastPathComponent)")
        }
        return pid
    }

    /// Decodes a wait status into an exit code or the signal that ended the process.
    static func decode(_ status: Int32) -> (code: Int32?, signal: Int32?) {
        let low = status & 0x7f
        if low == 0 { return ((status >> 8) & 0xff, nil) }
        if low != 0x7f { return (nil, low) }
        return (nil, nil)
    }
}
