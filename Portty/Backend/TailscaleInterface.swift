import Darwin

/// Whether this device has a tailnet address (100.64.0.0/10) on an up tunnel interface. It only relabels a DNS or
/// offline failure as "Tailscale off"; it never decides to skip a probe (02-RESEARCH A6, verified on device in plan 02-06).
enum TailscaleInterface {
    static func isUp() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let host = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if isTailnet(name: String(cString: entry.pointee.ifa_name), flags: entry.pointee.ifa_flags, address: host) {
                return true
            }
        }
        return false
    }

    /// Only a tunnel counts: carriers hand out the same 100.64/10 range on the cellular interface (WR-03, RFC 6598).
    static func isTailnet(name: String, flags: UInt32, address: UInt32) -> Bool {
        let upAndRunning = UInt32(IFF_UP | IFF_RUNNING)
        return name.hasPrefix("utun") && flags & upAndRunning == upAndRunning && isCGNAT(address)
    }

    /// `address` in host byte order.
    static func isCGNAT(_ address: UInt32) -> Bool {
        address & 0xFFC0_0000 == 0x6440_0000
    }
}
