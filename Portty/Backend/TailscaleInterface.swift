import Darwin

/// Whether this device has a tailnet address (100.64.0.0/10) on any interface. It only relabels a DNS or
/// offline failure as "Tailscale off"; it never decides to skip a probe (02-RESEARCH A6, verified on device in plan 02-06).
enum TailscaleInterface {
    static func isUp() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let host = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if isCGNAT(host) { return true }
        }
        return false
    }

    /// `address` in host byte order.
    static func isCGNAT(_ address: UInt32) -> Bool {
        address & 0xFFC0_0000 == 0x6440_0000
    }
}
