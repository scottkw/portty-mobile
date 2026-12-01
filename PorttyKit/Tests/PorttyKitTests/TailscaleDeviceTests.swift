import Foundation
import Testing
@testable import PorttyKit

@Suite("TailscaleDeviceTests")
struct TailscaleDeviceTests {
    private func fixtureData() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "devices", withExtension: "json", subdirectory: "Fixtures/tailscale"))
        return try Data(contentsOf: url)
    }

    private func device(name: String = "mac-x.tailnet.invalid", os: String = "macOS", tags: [String]? = nil,
                        external: Bool? = nil, connected: Bool? = nil) -> TailscaleDevice {
        TailscaleDevice(name: name, os: os, tags: tags ?? [], isExternal: external ?? false, connectedToControl: connected)
    }

    @Test func realFixtureDecodesAndHasTwoConnectedMacs() throws {
        let devices = try TailscaleDeviceList.decode(fixtureData())
        #expect(devices.count == 17)
        // 02-SPIKE-RESULTS: 4 of 17 are macOS, 2 connected and 2 not.
        let result = TailscaleDeviceList.macCandidates(devices)
        #expect(result.hosts.count == 2)
        #expect(result.skippedCount == 0)
        #expect(result.hosts.allSatisfy { $0.fqdn.hasSuffix(".tailnet.invalid") })
    }

    @Test(arguments: ["macOS", "macos", "MACOS"])
    func macOSAnyCasingQualifies(os: String) {
        #expect(TailscaleDeviceList.macCandidates([device(os: os)]).hosts.count == 1)
    }

    @Test(arguments: ["iOS", "linux", "windows", "", "macOS "])
    func otherOSDoesNot(os: String) {
        #expect(TailscaleDeviceList.macCandidates([device(os: os)]).hosts.isEmpty)
    }

    @Test func taggedExternalAndDisconnectedAreNotCandidates() {
        let result = TailscaleDeviceList.macCandidates([
            device(name: "a.tailnet.invalid", tags: ["tag:server"]),
            device(name: "b.tailnet.invalid", external: true),
            device(name: "c.tailnet.invalid", connected: false),
            device(name: "d.tailnet.invalid", connected: true),
            device(name: "e.tailnet.invalid", connected: nil),
        ])
        #expect(result.hosts.map(\.fqdn) == ["d.tailnet.invalid", "e.tailnet.invalid"])
        #expect(result.skippedCount == 0)
    }

    @Test func wireOmissionsMeanEmptyTagsAndNotExternal() throws {
        let json = #"{"devices":[{"name":"m.tailnet.invalid","os":"macOS","extra":{"k":1}}]}"#
        let devices = try TailscaleDeviceList.decode(Data(json.utf8))
        #expect(devices == [TailscaleDevice(name: "m.tailnet.invalid", os: "macOS", tags: [], isExternal: false, connectedToControl: nil)])
    }

    @Test(arguments: [
        #"{"devices":[{"os":"macOS"}]}"#,
        #"{"devices":[{"name":"m.tailnet.invalid"}]}"#,
        #"{"nodes":[]}"#,
        "not json",
    ])
    func malformedThrowsFixedMessage(body: String) {
        #expect(throws: TailscaleDirectoryError.malformed("devices response is not a device list")) {
            try TailscaleDeviceList.decode(Data(body.utf8))
        }
    }

    @Test func malformedMessageNeverEchoesBody() {
        do {
            _ = try TailscaleDeviceList.decode(Data(#"{"devices":[{"os":"SECRET-BODY-TEXT"}]}"#.utf8))
            Issue.record("expected a throw")
        } catch {
            #expect(!String(describing: error).contains("SECRET-BODY-TEXT"))
        }
    }

    @Test func invalidNameIsSkippedAndCounted() {
        let result = TailscaleDeviceList.macCandidates([
            device(name: "bad_name.tailnet.invalid"),
            device(name: "good.tailnet.invalid"),
            device(name: "nodots"),
        ])
        #expect(result.hosts.map(\.fqdn) == ["good.tailnet.invalid"])
        #expect(result.skippedCount == 2)
    }

    @Test func trailingDotIsAccepted() {
        let result = TailscaleDeviceList.macCandidates([device(name: "Studio.tailnet.invalid.")])
        #expect(result.hosts.map(\.fqdn) == ["studio.tailnet.invalid"])
    }

    @Test func scriptedDirectoryServesDemoAndErrors() async throws {
        let demo = ScriptedTailscaleDirectory.demo
        let found = try TailscaleDeviceList.macCandidates(await demo.devices())
        #expect(found.hosts.count == 2)
        #expect(try await demo.keyExpiry() == nil)

        let failing = ScriptedTailscaleDirectory(devicesResult: .failure(.credentialRejected), expiry: nil)
        await #expect(throws: TailscaleDirectoryError.credentialRejected) { try await failing.devices() }
    }
}
