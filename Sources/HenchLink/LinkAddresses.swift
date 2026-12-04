import Darwin
import Foundation
import SystemConfiguration

/// The addresses a phone can reach this Mac at, best first: its Bonjour name (which follows it across networks),
/// its LAN addresses, then Tailscale's (for away from home).
public enum LinkAddresses {
    public static func current() -> [String] {
        var addresses: [String] = []
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty { addresses.append("\(name).local") }
        let found = interfaceAddresses()
        addresses += found.filter { !isTailscale($0.address) }.sorted { rank($0.interface) < rank($1.interface) }.map(\.address)
        addresses += found.filter { isTailscale($0.address) }.map(\.address)
        return addresses.uniqued()
    }

    /// IPv4 addresses of interfaces that are up, without loopback and self-assigned ones.
    static func interfaceAddresses() -> [(interface: String, address: String)] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var found: [(String, String)] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            guard !text.hasPrefix("169.254.") else { continue }
            found.append((String(cString: entry.ifa_name), text))
        }
        return found
    }

    /// Tailscale's carrier-grade NAT range, 100.64.0.0/10.
    static func isTailscale(_ address: String) -> Bool {
        let parts = address.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    private static func rank(_ interface: String) -> Int {
        if interface.hasPrefix("en") { return 0 }
        if interface.hasPrefix("bridge") || interface.hasPrefix("vmnet") { return 2 }
        return 1
    }
}
