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
