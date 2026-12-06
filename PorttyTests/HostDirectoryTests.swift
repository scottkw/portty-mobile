import Foundation
import PorttyKit
import Synchronization
import Testing
@testable import Portty

/// What each fake Mac answers to a probe, changeable between refreshes, plus an in-flight gauge.
final class FakeMacs: Sendable {
    private let answers = Mutex<[String: Result<MacProbe, MacBackendError>]>([:])
    private let gauge = Mutex<(now: Int, peak: Int)>((0, 0))
    private let held = Mutex(false)
    let delay: Duration

    init(delay: Duration = .zero) {
        self.delay = delay
    }

    subscript(fqdn: String) -> Result<MacProbe, MacBackendError>? {
        get { answers.withLock { $0[fqdn] } }
        set { answers.withLock { $0[fqdn] = newValue } }
    }

    var peakInFlight: Int { gauge.withLock { $0.peak } }
    var inFlight: Int { gauge.withLock { $0.now } }

    /// While held, probes wait (until cancelled) instead of answering, so a test can act while one is in flight.
    func hold(_ on: Bool) { held.withLock { $0 = on } }

    func backend(_ host: MacHost) -> any MacBackend { FakeMacBackend(macs: self, fqdn: host.fqdn) }

    fileprivate func answer(_ fqdn: String) async throws -> MacProbe {
        gauge.withLock { $0.now += 1; $0.peak = max($0.peak, $0.now) }
        defer { gauge.withLock { $0.now -= 1 } }
        try await Task.sleep(for: delay)
        while held.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        // An unscripted Mac never answers.
        return try (self[fqdn] ?? .failure(.unreachable(.timeout))).get()
    }
}

private struct FakeMacBackend: MacBackend {
    let macs: FakeMacs
    let fqdn: String

    func probe() async throws -> MacProbe { try await macs.answer(fqdn) }
    func mintSessionCap(sessionID: String) async throws -> Capability { throw MacBackendError.unsupported("mint") }
    func mintDesktopCap() async throws -> Capability { throw MacBackendError.unsupported("mint") }
    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        throw MacBackendError.unsupported("open")
    }
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection { throw MacBackendError.unsupported("open") }
}

/// A Tailscale directory whose answers can change between calls (the host directory keeps one per credential).
final class FakeTailscale: TailscaleDirectory {
    private let state: Mutex<(devices: Result<[TailscaleDevice], TailscaleDirectoryError>, expiry: Date?)>
    private let gate = Mutex((held: false, inFlight: 0))
    let delay: Duration

    init(_ devices: Result<[TailscaleDevice], TailscaleDirectoryError>, expiry: Date? = nil, delay: Duration = .zero) {
        state = Mutex((devices, expiry))
        self.delay = delay
    }

    func set(_ devices: Result<[TailscaleDevice], TailscaleDirectoryError>) { state.withLock { $0.devices = devices } }

    var inFlight: Int { gate.withLock { $0.inFlight } }

    /// While held, device lists wait (until cancelled) instead of answering, so a test can act while one is loading.
    func hold(_ on: Bool) { gate.withLock { $0.held = on } }

    func devices() async throws -> [TailscaleDevice] {
        gate.withLock { $0.inFlight += 1 }
        defer { gate.withLock { $0.inFlight -= 1 } }
        try await Task.sleep(for: delay)
        while gate.withLock({ $0.held }) { try await Task.sleep(for: .milliseconds(5)) }
        return try state.withLock { $0.devices }.get()
    }

    func keyExpiry() async throws -> Date? { state.withLock { $0.expiry } }
}

/// A Keychain that is locked before first unlock.
private struct LockedStore: CredentialStore {
    func load() throws -> StoredCredential? { throw CredentialStoreError.locked }
    func save(_ stored: StoredCredential) throws { throw CredentialStoreError.locked }
    func delete() throws { throw CredentialStoreError.locked }
}

@MainActor
@Suite("HostDirectoryTests")
struct HostDirectoryTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    // Format-only fakes; no real key or secret.
    static let oauth = TailscaleCredential.oauthClient(id: "kFAKECLIENT1234", secret: "tskey-client-FAKE-SECRETVALUE")
    static let apiKey = TailscaleCredential.apiKey("tskey-api-kFAKEKEYID-FAKEKEYSECRET")

    static func session(_ id: String, _ name: String) -> SessionMeta {
        SessionMeta(id: id, name: name, status: "running", url: "https://x.example.invalid:7444/sessions/\(id)")
    }

    static func ready(_ names: String..., desktopAlways: Bool = true) -> Result<MacProbe, MacBackendError> {
        .success(MacProbe(sessions: names.map { session($0, $0) }, desktopAlways: desktopAlways))
    }

    static func device(_ name: String, os: String = "macOS") -> TailscaleDevice {
        TailscaleDevice(name: name, os: os, tags: [], isExternal: false, connectedToControl: true)
    }

    static func tempCache() -> HostCacheFile {
        HostCacheFile(url: FileManager.default.temporaryDirectory
            .appending(path: "HostDirectoryTests-\(UUID().uuidString)").appending(path: "hosts.json"))
    }

    static func make(
        _ macs: FakeMacs,
        store: any CredentialStore = InMemoryCredentialStore(),
        cache: HostCacheFile? = nil,
        tailscale: FakeTailscale = FakeTailscale(.success([])),
        interfaceUp: @escaping @Sendable () -> Bool = { true }
    ) -> HostDirectory {
        HostDirectory(
            makeBackend: { macs.backend($0) },
            credentialStore: store,
            cacheFile: cache,
            makeDirectory: { _ in tailscale },
            tailscaleInterfaceUp: interfaceUp,
            interfaceReReadDelay: .milliseconds(10),
            now: { now },
            calendar: calendar
        )
    }

    static func record(_ fqdn: String, _ source: HostSource, _ state: HostState?, sessions: [CachedSession] = []) -> HostRecord {
        HostRecord(fqdn: fqdn, source: source, lastState: state, seenPortty: state == .ready, desktopAlways: true, sessions: sessions)
    }

    private func entry(_ directory: HostDirectory, _ fqdn: String) throws -> HostEntry {
        try #require(directory.entries.first { $0.id == fqdn })
    }

    /// Polls until `condition` holds. The deadline only bounds a failure: the full parallel run shares one main actor,
    /// so a state change can take several seconds to land (5 s timed out there).
    private func wait(_ timeout: Duration = .seconds(60), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    // MARK: Cache, sources and states

    @Test func cachedMacsShowAtOnceAsCheckingWithTheirLastState() throws {
        let cache = Self.tempCache()
        try cache.save(HostCache(refreshedAt: Self.now, hosts: [
            Self.record("studio.example.invalid", .tailscale, .ready, sessions: [CachedSession(id: "s1", name: "build")]),
            Self.record("air.example.invalid", .typed, .unreachable),
        ]))
        let directory = Self.make(FakeMacs(), cache: cache)
        #expect(directory.entries.map(\.id) == ["air.example.invalid", "studio.example.invalid"])
        let studio = try entry(directory, "studio.example.invalid")
        #expect(studio.phase == .checking(lastKnown: .ready))
        #expect(studio.sessions == [CachedSession(id: "s1", name: "build")])
        #expect(studio.source == .tailscale)
        #expect(try entry(directory, "air.example.invalid").phase == .checking(lastKnown: .unreachable))
    }

    @Test func refreshMergesTailscaleAndTypedMacsAndMapsEachState() async throws {
        let macs = FakeMacs()
        macs["studio.example.invalid"] = Self.ready("build")
        macs["other.example.invalid"] = .failure(.otherAccount)
        macs["typed.example.invalid"] = .failure(.unreachable(.refused))
        let store = InMemoryCredentialStore()
        try store.save(StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil))
        let tailscale = FakeTailscale(.success([
            Self.device("studio.example.invalid"), Self.device("other.example.invalid"), Self.device("phone.example.invalid", os: "iOS"),
        ]))
        let directory = Self.make(macs, store: store, tailscale: tailscale)
        try directory.addTyped("typed.example.invalid")
        await directory.refresh()

        #expect(directory.entries.map(\.id) == ["other.example.invalid", "studio.example.invalid", "typed.example.invalid"])
        let studio = try entry(directory, "studio.example.invalid")
        #expect(studio.phase == .resolved(.ready))
        #expect(studio.source == .tailscale)
        #expect(studio.sessions.map(\.name) == ["build"])
        #expect(try entry(directory, "other.example.invalid").phase == .resolved(.otherAccount))
        #expect(try entry(directory, "other.example.invalid").seenPortty)

        // A refusal from a Mac never seen as Portty: Nothing shared, hedged.
        var typed = try entry(directory, "typed.example.invalid")
        #expect(typed.phase == .resolved(.nothingShared))
        #expect(!typed.seenPortty)
        #expect(typed.source == .typed)

        // Once it answers as Portty, a later refusal is plain Nothing shared, never Not running Portty.
        macs["typed.example.invalid"] = Self.ready("x")
        await directory.refresh()
        #expect(try entry(directory, "typed.example.invalid").phase == .resolved(.ready))
        macs["typed.example.invalid"] = .failure(.unreachable(.refused))
        await directory.refresh()
        typed = try entry(directory, "typed.example.invalid")
        #expect(typed.phase == .resolved(.nothingShared))
        #expect(typed.seenPortty)
    }

    @Test func atMostFiveProbesRunAtOnce() async throws {
        let cache = Self.tempCache()
        let names = (1...12).map { "mac\($0).example.invalid" }
        try cache.save(HostCache(refreshedAt: nil, hosts: names.map { Self.record($0, .typed, nil) }))
        let macs = FakeMacs(delay: .milliseconds(200))
        for name in names { macs[name] = Self.ready("s") }
        let directory = Self.make(macs, cache: cache)
        await directory.refresh()
        #expect(macs.peakInFlight == HostDirectory.maxConcurrentProbes)
        #expect(directory.entries.allSatisfy { $0.phase == .resolved(.ready) })
    }

    @Test func dnsFailureReReadsTheInterfaceBeforeChoosingTailscaleOff() async throws {
        let macs = FakeMacs()
        macs["mac.example.invalid"] = .failure(.unreachable(.dns))
        // First reading stale ("up" with the VPN off, seen on iPhone), second reading correct.
        let readings = Mutex([true, false])
        let stale = Self.make(macs, interfaceUp: { readings.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } })
        try stale.addTyped("mac.example.invalid")
        await stale.refresh()
        #expect(try entry(stale, "mac.example.invalid").phase == .resolved(.tailscaleOff))

        let up = Self.make(macs, interfaceUp: { true })
        try up.addTyped("mac.example.invalid")
        await up.refresh()
        #expect(try entry(up, "mac.example.invalid").phase == .resolved(.unreachable))
    }

    @Test func rejectedCredentialShowsExpiredAndKeepsEveryMac() async throws {
        let macs = FakeMacs()
        macs["studio.example.invalid"] = Self.ready("build")
        macs["typed.example.invalid"] = Self.ready("t")
        let cache = Self.tempCache()
        try cache.save(HostCache(refreshedAt: nil, hosts: [Self.record("studio.example.invalid", .tailscale, .ready)]))
        let store = InMemoryCredentialStore()
        try store.save(StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil))
        let directory = Self.make(macs, store: store, cache: cache, tailscale: FakeTailscale(.failure(.credentialRejected)))
        try directory.addTyped("typed.example.invalid")
        await directory.refresh()
        #expect(directory.credentialBanner == .expired)
        #expect(!directory.refreshFailed)
        #expect(directory.entries.map(\.id) == ["studio.example.invalid", "typed.example.invalid"])
        #expect(directory.entries.allSatisfy { $0.phase == .resolved(.ready) })
    }

    @Test func networkFailureOnlyMarksTheRefreshFailed() async throws {
        let macs = FakeMacs()
        macs["studio.example.invalid"] = Self.ready("build")
        let store = InMemoryCredentialStore()
        try store.save(StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil))
        let tailscale = FakeTailscale(.success([Self.device("studio.example.invalid")]))
        let directory = Self.make(macs, store: store, tailscale: tailscale)
        await directory.refresh()
        tailscale.set(.failure(.transient("offline")))
        await directory.refresh()
        #expect(directory.refreshFailed)
        #expect(directory.credentialBanner == nil)
        #expect(directory.entries.map(\.id) == ["studio.example.invalid"])
        tailscale.set(.success([Self.device("studio.example.invalid")]))
        await directory.refresh()
        #expect(!directory.refreshFailed)
    }

    @Test func lockedKeychainSkipsTailscaleWithoutABanner() async throws {
        let macs = FakeMacs()
        macs["typed.example.invalid"] = Self.ready("t")
        let directory = Self.make(macs, store: LockedStore())
        try directory.addTyped("typed.example.invalid")
        await directory.refresh()
        #expect(directory.credentialBanner == nil)
        #expect(!directory.refreshFailed)
        #expect(try entry(directory, "typed.example.invalid").phase == .resolved(.ready))
    }

    @Test func tailscaleMacsMissingFromTheListLeaveButTypedMacsStay() async throws {
        let macs = FakeMacs()
        let store = InMemoryCredentialStore()
        try store.save(StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil))
        let tailscale = FakeTailscale(.success([Self.device("a.example.invalid"), Self.device("b.example.invalid")]))
        let directory = Self.make(macs, store: store, tailscale: tailscale)
        try directory.addTyped("c.example.invalid")
        await directory.refresh()
        #expect(directory.entries.map(\.id) == ["a.example.invalid", "b.example.invalid", "c.example.invalid"])
        tailscale.set(.success([Self.device("a.example.invalid")]))
        await directory.refresh()
        #expect(directory.entries.map(\.id) == ["a.example.invalid", "c.example.invalid"])
    }

    @Test func aMacFoundBothWaysIsOneTypedRow() async throws {
        let directory = Self.make(FakeMacs(), tailscale: FakeTailscale(.success([Self.device("studio.example.invalid")])))
        try directory.addTyped("studio.example.invalid")
        try await directory.connect(Self.oauth, manualExpiryDays: nil)
        #expect(directory.entries.map(\.id) == ["studio.example.invalid"])
        #expect(directory.entries.first?.source == .typed)
    }

    @Test func typingANameTailscaleFoundIsADuplicate() async throws {
        let directory = Self.make(FakeMacs(), tailscale: FakeTailscale(.success([Self.device("studio.example.invalid")])))
        try await directory.connect(Self.oauth, manualExpiryDays: nil)
        #expect(throws: TypedHostError.duplicate) { try directory.addTyped("Studio.Example.Invalid.") }
        #expect(directory.entries.count == 1)
    }

    @Test func orderIsByDisplayNameAndDoesNotChangeWithState() async throws {
        let cache = Self.tempCache()
        try cache.save(HostCache(refreshedAt: nil, hosts: [
            Self.record("zeta.a.example.invalid", .typed, .ready),
            Self.record("Alpha.example.invalid".lowercased(), .typed, .unreachable),
            Self.record("mid.example.invalid", .typed, nil),
        ]))
        let macs = FakeMacs()
        macs["zeta.a.example.invalid"] = .failure(.unreachable(.timeout))
        macs["alpha.example.invalid"] = Self.ready("x")
        macs["mid.example.invalid"] = .failure(.otherAccount)
        let directory = Self.make(macs, cache: cache)
        let launchOrder = directory.entries.map(\.id)
        #expect(launchOrder == ["alpha.example.invalid", "mid.example.invalid", "zeta.a.example.invalid"])
        await directory.refresh()
        #expect(directory.entries.map(\.id) == launchOrder)
        #expect(try entry(directory, "zeta.a.example.invalid").phase == .resolved(.unreachable))
    }

    @Test func aCancelledRefreshLeavesEveryEntryAsItWas() async throws {
        let macs = FakeMacs()
        macs["a.example.invalid"] = Self.ready("x")
        let directory = Self.make(macs)
        try directory.addTyped("a.example.invalid")
        // Wait for addTyped's own probe instead of a refresh: an overlapping refresh could return first, and the
        // still-sleeping addTyped probe would then read the timeout scripted below and apply it (02-14 flake).
        #expect(await wait { (try? entry(directory, "a.example.invalid").isChecking) == false })
        #expect(try entry(directory, "a.example.invalid").phase == .resolved(.ready))

        // The refresh's probe is held until the cancel, so it is cancelled in flight whatever the machine's load.
        macs["a.example.invalid"] = .failure(.unreachable(.timeout))
        macs.hold(true)
        let refresh = Task { await directory.refresh() }
        #expect(await wait { macs.inFlight == 1 })
        refresh.cancel()
        await refresh.value
        #expect(try entry(directory, "a.example.invalid").phase == .resolved(.ready))
    }

    @Test func checkAgainProbesOneMac() async throws {
        let macs = FakeMacs()
        macs["a.example.invalid"] = .failure(.unreachable(.timeout))
        let directory = Self.make(macs)
        try directory.addTyped("a.example.invalid")
        await directory.refresh()
        #expect(try entry(directory, "a.example.invalid").phase == .resolved(.unreachable))
        macs["a.example.invalid"] = Self.ready("x")
        await directory.checkAgain("a.example.invalid")
        #expect(try entry(directory, "a.example.invalid").phase == .resolved(.ready))
    }

    @Test func removeTypedDropsOnlyThatMac() async throws {
        let cache = Self.tempCache()
        let directory = Self.make(FakeMacs(), cache: cache)
        try directory.addTyped("a.example.invalid")
        try directory.addTyped("b.example.invalid")
        directory.removeTyped("a.example.invalid")
        #expect(directory.entries.map(\.id) == ["b.example.invalid"])
        #expect(cache.load()?.hosts.map(\.fqdn) == ["b.example.invalid"])
    }

    // MARK: Credentials

    @Test func rejectedConnectKeepsThePreviousCredential() async throws {
        let store = InMemoryCredentialStore()
        let previous = StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil)
        try store.save(previous)
        let directory = Self.make(FakeMacs(), store: store, tailscale: FakeTailscale(.failure(.credentialRejected)))
        await #expect(throws: HostDirectory.ConnectError.rejected) {
            try await directory.connect(Self.apiKey, manualExpiryDays: 30)
        }
        #expect(try store.load() == previous)
    }

    @Test func unreachableConnectSavesNothing() async throws {
        let store = InMemoryCredentialStore()
        let directory = Self.make(FakeMacs(), store: store, tailscale: FakeTailscale(.failure(.transient("offline"))))
        await #expect(throws: HostDirectory.ConnectError.unreachable) {
            try await directory.connect(Self.oauth, manualExpiryDays: nil)
        }
        #expect(try store.load() == nil)
    }

    @Test func acceptedConnectReplacesTheOtherKind() async throws {
        let store = InMemoryCredentialStore()
        try store.save(StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil))
        let expiry = Self.now.addingTimeInterval(60 * 86_400)
        let directory = Self.make(FakeMacs(), store: store, tailscale: FakeTailscale(.success([]), expiry: expiry))
        try await directory.connect(Self.apiKey, manualExpiryDays: nil)
        let stored = try #require(try store.load())
        #expect(stored.credential.kind == .apiKey)
        #expect(stored.expiresAt == expiry)
        #expect(stored.expirySource == .lookup)
        #expect(directory.credential?.kind == .apiKey)
        #expect(directory.credential?.expiry == .ok(60))
        #expect(directory.credentialBanner == nil)
    }

    /// WR-05: removing the credential while a refresh is loading the device list must not bring its Macs back.
    @Test func removingTheCredentialDuringARefreshKeepsTailscaleMacsGone() async throws {
        let store = InMemoryCredentialStore()
        try store.save(StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil))
        let tailscale = FakeTailscale(.success([Self.device("studio.example.invalid")]))
        tailscale.hold(true)
        let directory = Self.make(FakeMacs(), store: store, tailscale: tailscale)
        let refresh = Task { await directory.refresh() }
        #expect(await wait { tailscale.inFlight == 1 })
        try directory.removeCredential()
        tailscale.hold(false)
        await refresh.value
        #expect(!directory.entries.contains { $0.source == .tailscale })
    }

    @Test func aCancelledConnectSavesNothing() async throws {
        let store = InMemoryCredentialStore()
        let previous = StoredCredential(credential: Self.oauth, expiresAt: nil, expirySource: nil)
        try store.save(previous)
        let tailscale = FakeTailscale(.success([Self.device("studio.example.invalid")]))
        tailscale.hold(true)
        let directory = Self.make(FakeMacs(), store: store, tailscale: tailscale)
        let connect = Task { try await directory.connect(Self.apiKey, manualExpiryDays: 30) }
        #expect(await wait { tailscale.inFlight == 1 })
        connect.cancel()
        await #expect(throws: HostDirectory.ConnectError.cancelled) { try await connect.value }
        #expect(try store.load() == previous)
        #expect(directory.entries.isEmpty)
    }

    @Test func apiKeyExpiringSoonShowsTheBanner() async throws {
        let expiry = Self.now.addingTimeInterval(5 * 86_400)
        let directory = Self.make(FakeMacs(), tailscale: FakeTailscale(.success([]), expiry: expiry))
        try await directory.connect(Self.apiKey, manualExpiryDays: nil)
        #expect(directory.credentialBanner == .expiring(5))
    }

    @Test func storedExpiryGivesTheBannerOnLaunch() throws {
        let store = InMemoryCredentialStore()
        try store.save(StoredCredential(credential: Self.apiKey, expiresAt: Self.now.addingTimeInterval(86_400), expirySource: .manual))
        #expect(Self.make(FakeMacs(), store: store).credentialBanner == .expiring(1))
        try store.save(StoredCredential(credential: Self.apiKey, expiresAt: Self.now.addingTimeInterval(-1), expirySource: .manual))
        #expect(Self.make(FakeMacs(), store: store).credentialBanner == .expired)
    }

    @Test func apiKeyWithNoExpiryNeedsDays() async throws {
        let store = InMemoryCredentialStore()
        let directory = Self.make(FakeMacs(), store: store, tailscale: FakeTailscale(.success([]), expiry: nil))
        await #expect(throws: HostDirectory.ConnectError.needsExpiryDays) {
            try await directory.connect(Self.apiKey, manualExpiryDays: nil)
        }
        #expect(try store.load() == nil)

        try await directory.connect(Self.apiKey, manualExpiryDays: 30)
        let stored = try #require(try store.load())
        #expect(stored.expirySource == .manual)
        #expect(stored.expiresAt == Self.calendar.date(byAdding: .day, value: 30, to: Self.now))
        #expect(directory.credentialBanner == nil)
    }

    @Test func removeCredentialDropsTailscaleMacsOnly() async throws {
        let cache = Self.tempCache()
        let store = InMemoryCredentialStore()
        let directory = Self.make(FakeMacs(), store: store, cache: cache,
                                  tailscale: FakeTailscale(.success([Self.device("studio.example.invalid")])))
        try directory.addTyped("typed.example.invalid")
        try await directory.connect(Self.oauth, manualExpiryDays: nil)
        #expect(directory.entries.count == 2)
        try directory.removeCredential()
        #expect(try store.load() == nil)
        #expect(directory.credential == nil)
        #expect(directory.entries.map(\.id) == ["typed.example.invalid"])
        #expect(cache.load()?.hosts.map(\.fqdn) == ["typed.example.invalid"])
    }

    @Test func theCacheFileNeverHoldsTheSecret() async throws {
        let cache = Self.tempCache()
        let directory = Self.make(FakeMacs(), cache: cache,
                                  tailscale: FakeTailscale(.success([Self.device("studio.example.invalid")])))
        try await directory.connect(Self.oauth, manualExpiryDays: nil)
        let text = String(decoding: try Data(contentsOf: cache.url), as: UTF8.self)
        #expect(text.contains("studio.example.invalid"))
        #expect(!text.contains("tskey"))
        #expect(!text.contains("FAKECLIENT"))

        try await directory.connect(Self.apiKey, manualExpiryDays: 30)
        let after = String(decoding: try Data(contentsOf: cache.url), as: UTF8.self)
        #expect(!after.contains("tskey"))
        #expect(!after.contains("FAKEKEY"))
    }

    // MARK: Presentation

    static func entry(_ state: HostState?, seenPortty: Bool = true, desktopAlways: Bool = true, checking: Bool = false) throws -> HostEntry {
        HostEntry(host: try MacHost("mac.example.invalid"), source: .typed,
                  phase: checking ? .checking(lastKnown: state) : .resolved(try #require(state)),
                  sessions: [], desktopAlways: desktopAlways, seenPortty: seenPortty)
    }

    @Test func eachStateHasItsSymbolRoleLabelAndExplanation() throws {
        typealias Row = HostRowContent
        #expect(Row.make(entry: try Self.entry(.ready)) ==
            Row(statusLabel: "Ready", symbol: "checkmark.circle.fill", role: .good, explanation: nil, action: nil, desktopFooter: nil))
        #expect(Row.make(entry: try Self.entry(.nothingShared, seenPortty: true, desktopAlways: false)) ==
            Row(statusLabel: "Nothing shared", symbol: "tray", role: .neutral,
                explanation: "Portty is running, but nothing is shared from this Mac. Share a session in Portty on the Mac, then pull down to refresh.",
                action: nil, desktopFooter: nil))
        #expect(Row.make(entry: try Self.entry(.nothingShared, seenPortty: false, desktopAlways: false)) ==
            Row(statusLabel: "Nothing shared, or Portty isn't running", symbol: "tray", role: .neutral,
                explanation: "This Mac refused the connection. Share a session in Portty on this Mac, or open Portty on it, then pull down to refresh.",
                action: nil, desktopFooter: nil))
        #expect(Row.make(entry: try Self.entry(.notRunningPortty)) ==
            Row(statusLabel: "Not running Portty", symbol: "questionmark.app", role: .neutral,
                explanation: "This device didn't answer like a Mac running Portty. Check the name, and that Portty 2.0 or later is running.",
                action: .getPortty, desktopFooter: nil))
        #expect(Row.make(entry: try Self.entry(.otherAccount)) ==
            Row(statusLabel: "Other account", symbol: "person.crop.circle.badge.exclamationmark", role: .attention,
                explanation: "This Mac uses a different Tailscale account. Portty only opens Macs signed in to the same account. Sign in to the same account in the Tailscale app.",
                action: nil, desktopFooter: nil))
        #expect(Row.make(entry: try Self.entry(.tailscaleOff)) ==
            Row(statusLabel: "Tailscale off", symbol: "network.slash", role: .attention,
                explanation: "This device isn't connected to Tailscale. Open the Tailscale app and connect, then pull down to refresh.",
                action: .getTailscale, desktopFooter: nil))
        #expect(Row.make(entry: try Self.entry(.unreachable)) ==
            Row(statusLabel: "Can't reach", symbol: "wifi.exclamationmark", role: .attention,
                explanation: "The Mac didn't answer. It may be offline or asleep. Wake it, and to keep it reachable turn on Wake for network access in System Settings on the Mac. Then check again.",
                action: .checkMacAgain, desktopFooter: nil))
    }

    @Test func checkingShowsCheckingAndKeepsTheLastKnownRows() throws {
        let fresh = HostRowContent.make(entry: try Self.entry(nil, checking: true))
        #expect(fresh.statusLabel == "Checking...")
        #expect(fresh.explanation == nil)
        let cached = HostRowContent.make(entry: try Self.entry(.otherAccount, checking: true))
        #expect(cached.statusLabel == "Checking...")
        #expect(cached.explanation?.hasPrefix("This Mac uses a different Tailscale account.") == true)
    }

    @Test func desktopOffIsAFooterUnderAReadyMac() throws {
        #expect(HostRowContent.make(entry: try Self.entry(.ready, desktopAlways: false)).desktopFooter ==
            "Desktop is off. Turn on Always-available desktop in Portty on the Mac to open its screen.")
        #expect(HostRowContent.make(entry: try Self.entry(.ready, desktopAlways: true)).desktopFooter == nil)
        #expect(HostRowContent.make(entry: try Self.entry(.nothingShared, desktopAlways: false)).desktopFooter == nil)
    }

    @Test func bannerCopyPluralises() {
        #expect(CredentialBanner.expiring(0).deadEnd(for: .apiKey).title == "Tailscale key expires today")
        #expect(CredentialBanner.expiring(1).deadEnd(for: .apiKey).title == "Tailscale key expires in 1 day")
        #expect(CredentialBanner.expiring(5).deadEnd(for: .apiKey).title == "Tailscale key expires in 5 days")
        #expect(CredentialBanner.expiring(5).deadEnd(for: .apiKey).body == "Replace it to keep finding new Macs.")
        #expect(CredentialBanner.expired.deadEnd(for: .apiKey).title == "Tailscale key expired")
        #expect(CredentialBanner.expired.deadEnd(for: .apiKey).body ==
            "Your cached and typed Macs still work. Replace the key to find new Macs.")
    }

    @Test func rejectedOAuthClientBannerSaysClientNotKey() {
        #expect(CredentialBanner.expired.deadEnd(for: .oauthClient).title == "Tailscale client stopped working")
        #expect(CredentialBanner.expired.deadEnd(for: .oauthClient).body ==
            "Your cached and typed Macs still work. Replace the client to find new Macs.")
        #expect(SettingsCredentialRow.Action.replace(.oauthClient).title == "Replace Client")
    }

    @Test func storeKnowsReadOnlyOnlyForSessionsItHolds() async throws {
        let store = TerminalSessionStore()
        #expect(!store.isKnownReadOnly(fqdn: "mac.example.invalid", sessionID: "s1"))
        #expect(store.count == 0)
        let script = MacScript(
            probe: MacProbe(sessions: [Self.session("s1", "build")], desktopAlways: false),
            sessionCaps: ["s1": "CAP"],
            desktopCap: nil,
            terminal: [
                .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
                .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
                .server(.binary(Data([0x20]) + Data(#"{"offset":0}"#.utf8))),
            ],
            desktop: [],
            sessionInfo: ["s1": SessionInfo(id: "s1", name: "build", status: "running", hostname: "scripted", perms: "read")]
        )
        let route = SessionRoute(host: try MacHost("mac.example.invalid"), sessionID: "s1", sessionName: "build")
        let model = store.model(for: route, makeBackend: { ScriptedMacBackend(script: script) })
        await model.run()
        #expect(await wait { model.isReadOnly })
        #expect(store.isKnownReadOnly(fqdn: "mac.example.invalid", sessionID: "s1"))
        #expect(!store.isKnownReadOnly(fqdn: "mac.example.invalid", sessionID: "s2"))
        #expect(store.count == 1)
        await model.stop()
    }
}
