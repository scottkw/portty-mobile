import Foundation
import PorttyKit
import Testing
@testable import Portty

@Suite("LiveMacBackendShapeTests")
struct LiveMacBackendShapeTests {
    @Test func refusedHTTPSCarriesTheStreamKeysAndClassifiesAsRefused() {
        let error = NSError(
            domain: NSURLErrorDomain, code: -1200,
            userInfo: ["_kCFStreamErrorDomainKey": 3, "_kCFStreamErrorCodeKey": -9816])
        let shape = LiveMacBackend.shape(of: error)
        #expect(shape == NetworkErrorShape(urlErrorCode: -1200, streamErrorDomain: 3, streamErrorCode: -9816))
        #expect(UnreachableKind.classify(shape) == .refused)
    }

    /// A guest dials the link's own host and port (8443, not MacHost's 7444) with the link's Origin byte for byte.
    @Test func guestSignalRequestCarriesLinkOrigin() throws {
        let link = try GuestLink.parse("https://studio.tail1234.ts.net:8443/desktop/guest/?cap=abc.DEF-1_~").get()
        let request = LiveMacBackend(host: try MacHost(link.host)).guestSignalRequest(for: link)
        let url = try #require(request.url)
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "wss")
        #expect(parts.host == "studio.tail1234.ts.net")
        #expect(parts.port == 8443)
        #expect(parts.path == "/desktop/guest/ws")
        #expect(parts.queryItems == [URLQueryItem(name: "cap", value: "abc.DEF-1_~")])
        #expect(url.query == "cap=abc.DEF-1_~")
        #expect(request.value(forHTTPHeaderField: "Origin") == "https://studio.tail1234.ts.net:8443")
        #expect(request.allHTTPHeaderFields?.count == 1)
    }

    /// Refactor regression: the own-account desktop signal keeps the host's Origin.
    @Test func desktopSignalRequestCarriesHostOrigin() throws {
        let host = try MacHost("studio.tail1234.ts.net")
        let request = LiveMacBackend(host: host).desktopSignalRequest(cap: Capability(token: "t0k"))
        #expect(request.url?.absoluteString == "wss://studio.tail1234.ts.net:7444/desktop/ws?cap=t0k")
        #expect(request.value(forHTTPHeaderField: "Origin") == host.origin)
        #expect(host.origin == "https://studio.tail1234.ts.net:7444")
    }

    @Test(arguments: [
        (204, GuestCheckResult.ok),
        (401, .linkInvalid(status: 401)),
        (410, .linkInvalid(status: 410)),
        (403, .refused),
        (429, .full),
        (500, .other(status: 500)),
        (200, .other(status: 200)),
    ] as [(Int, GuestCheckResult)])
    func guestCheckStatus(status: Int, expected: GuestCheckResult) {
        #expect(LiveMacBackend.guestCheckResult(status: status) == expected)
    }

    @Test func plainURLErrorHasNoStreamKeys() {
        #expect(LiveMacBackend.shape(of: URLError(.timedOut)) == NetworkErrorShape(urlErrorCode: -1001, streamErrorDomain: nil, streamErrorCode: nil))
    }

    @Test(arguments: [
        (UInt32(0x6440_0000), true),  // 100.64.0.0
        (0x6464_6464, true),          // 100.100.100.100
        (0x647F_FFFF, true),          // 100.127.255.255
        (0x643F_FFFF, false),         // 100.63.255.255
        (0x6480_0000, false),         // 100.128.0.0
        (0xC0A8_010A, false),         // 192.168.1.10
        (0x0A00_0001, false),         // 10.0.0.1
    ] as [(UInt32, Bool)])
    func cgnatRange(address: UInt32, expected: Bool) {
        #expect(TailscaleInterface.isCGNAT(address) == expected)
    }

    /// WR-03: a carrier-grade NAT address on cellular is not Tailscale; only an up, running utun counts.
    @Test(arguments: [
        ("utun4", UInt32(IFF_UP | IFF_RUNNING), true),
        ("pdp_ip0", UInt32(IFF_UP | IFF_RUNNING), false),
        ("en0", UInt32(IFF_UP | IFF_RUNNING), false),
        ("utun4", UInt32(IFF_UP), false),
        ("utun4", UInt32(0), false),
    ] as [(String, UInt32, Bool)])
    func onlyAnUpTunnelCountsAsTailscale(name: String, flags: UInt32, expected: Bool) {
        #expect(TailscaleInterface.isTailnet(name: name, flags: flags, address: 0x6464_6464) == expected)
        #expect(!TailscaleInterface.isTailnet(name: name, flags: flags, address: 0xC0A8_010A))
    }
}
