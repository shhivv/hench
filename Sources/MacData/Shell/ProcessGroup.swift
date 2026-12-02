import Darwin
import Foundation

/// Signals and inspects a process group the host started. The group id is the leader's pid; callers keep the
/// leader unreaped while they signal, so the id cannot be reused by an unrelated group meanwhile.
enum ProcessGroup {
    /// Live members of the group (zombies and the excluded pid left out).
    static func liveMembers(_ pgid: pid_t, excluding excluded: pid_t? = nil) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 512)
        let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pgid), &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        guard bytes > 0 else { return [] }
        return buffer.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 0 && $0 != excluded && isLive($0) }
    }

    /// Whether a process exists and is not a zombie. `proc_pidinfo` fails for zombies, which is what we want.
    static func isLive(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_status != 5  // SZOMB
    }

    static func signal(_ pgid: pid_t, _ signal: Int32) {
        _ = killpg(pgid, signal)
    }

    /// Ends every live member except `excluded`: `first` (SIGTERM), then SIGKILL after `grace` seconds.
    /// Returns how many members there were. No kernel event reports a non-child leaving a group, so this
    /// polls membership every 10 ms, bounded by the grace period and one second after SIGKILL.
    @discardableResult
    static func terminate(_ pgid: pid_t, excluding excluded: pid_t?, first: Int32 = SIGTERM, grace: Double) -> Int {
        let members = liveMembers(pgid, excluding: excluded)
        guard !members.isEmpty else { return 0 }
        signal(pgid, first)
        if waitUntilEmpty(pgid, excluding: excluded, seconds: grace) { return members.count }
        signal(pgid, SIGKILL)
        _ = waitUntilEmpty(pgid, excluding: excluded, seconds: 1)
        return members.count
    }

    static func waitUntilEmpty(_ pgid: pid_t, excluding excluded: pid_t?, seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if liveMembers(pgid, excluding: excluded).isEmpty { return true }
            usleep(10_000)
        }
        return liveMembers(pgid, excluding: excluded).isEmpty
    }
}
