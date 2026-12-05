import Foundation
import Observation
import os
import PorttyKit

struct HostEntry: Identifiable, Equatable {
    enum Phase: Equatable {
        /// Waiting for this run's probe; shows the last known state (from the cache or an earlier probe) meanwhile.
        case checking(lastKnown: HostState?)
        case resolved(HostState)
    }

    let host: MacHost
    var source: HostSource
    var phase: Phase
    var sessions: [CachedSession]
    var desktopAlways: Bool
    /// Answered as Portty at least once; never cleared by a refusal (picks the hedged copy, CONTEXT Host states).
    var seenPortty: Bool

    var id: String { host.fqdn }

    var state: HostState? {
        switch phase {
        case .checking(let lastKnown): lastKnown
        case .resolved(let state): state
        }
    }

    var isChecking: Bool {
        if case .checking = phase { true } else { false }
    }
}

enum TypedHostError: Error, Equatable {
    case empty, invalid, duplicate
}

/// What Settings and the banners may know about the stored credential; never the secret.
struct CredentialSummary: Equatable {
    let kind: TailscaleCredential.Kind
    let clientIDSuffix: String?
    /// nil for an OAuth client.
    let expiry: KeyExpiry.Status?
}

enum CredentialBanner: Equatable {
    case expiring(Int)
    case expired
}

/// The Macs in the list from three sources: the cache (instant on launch), typed names (no credential needed) and the
/// Tailscale device list. Each Mac is probed on its own, at most five at a time, and labelled with one host state.
@MainActor @Observable
final class HostDirectory {
    enum ConnectError: Error, Equatable {
        case rejected, unreachable, needsExpiryDays, storeFailed
        /// The sheet went away or the task was cancelled: nothing was saved.
        case cancelled
    }

    /// RESEARCH Pattern 3: one asleep Mac (5 s probe timeout) never blocks the others.
    static let maxConcurrentProbes = 5
    private nonisolated static let log = Logger(subsystem: "app.portty.mobile", category: "hosts")

    private(set) var entries: [HostEntry] = []
    private(set) var credential: CredentialSummary?
    private(set) var credentialBanner: CredentialBanner?
    private(set) var refreshFailed = false
    private(set) var isLoadingFirstList = false
    /// This device's own tailnet interface, the checklist's row 1 (RESEARCH Q1: no other app is ever probed).
    private(set) var tailscaleUp = false
    /// UI-SPEC U-02: some Mac answered 200 as Portty with a shared session or Always-available desktop on. Stored once
    /// and never cleared by the app; the checklist then leaves the host list for good.
    private(set) var isSetUp: Bool
    static let setUpKey = "setUpComplete"
    /// Demo Mode's directory (`demo()`): the host list shows the Demo banner and Exit Demo.
    let isDemo: Bool

    @ObservationIgnored private let makeBackend: @MainActor (MacHost) -> any MacBackend
    @ObservationIgnored private let credentialStore: any CredentialStore
    @ObservationIgnored private let cacheFile: HostCacheFile?
    @ObservationIgnored private let makeDirectory: (TailscaleCredential) -> any TailscaleDirectory
    @ObservationIgnored private let tailscaleInterfaceUp: @Sendable () -> Bool
    @ObservationIgnored private let interfaceReReadDelay: Duration
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var credentialRejected = false
    /// One directory per credential, so an OAuth access token is reused across refreshes (02-08).
    @ObservationIgnored private var tailscale: (credential: TailscaleCredential, directory: any TailscaleDirectory)?
    @ObservationIgnored private var refreshedAt: Date?
    /// nil for Demo Mode and tests: the flag then lives only in memory.
    @ObservationIgnored private let setupDefaults: UserDefaults?

    init(
        makeBackend: @escaping @MainActor (MacHost) -> any MacBackend,
        credentialStore: any CredentialStore,
        cacheFile: HostCacheFile?,
        makeDirectory: @escaping (TailscaleCredential) -> any TailscaleDirectory,
        tailscaleInterfaceUp: @escaping @Sendable () -> Bool,
        interfaceReReadDelay: Duration = .milliseconds(500),
        now: @escaping () -> Date,
        calendar: Calendar,
        isDemo: Bool = false,
        setupDefaults: UserDefaults? = nil
    ) {
        self.isDemo = isDemo
        self.setupDefaults = setupDefaults
        isSetUp = setupDefaults?.bool(forKey: Self.setUpKey) ?? false
        self.makeBackend = makeBackend
        self.credentialStore = credentialStore
        self.cacheFile = cacheFile
        self.makeDirectory = makeDirectory
        self.tailscaleInterfaceUp = tailscaleInterfaceUp
        self.interfaceReReadDelay = interfaceReReadDelay
        self.now = now
        self.calendar = calendar
        tailscaleUp = tailscaleInterfaceUp()
        if let cache = cacheFile?.load() {
            refreshedAt = cache.refreshedAt
            entries = cache.hosts.compactMap { record in
                guard let host = try? MacHost(record.fqdn) else { return nil }
                return HostEntry(host: host, source: record.source, phase: .checking(lastKnown: record.lastState),
                                 sessions: record.sessions, desktopAlways: record.desktopAlways, seenPortty: record.seenPortty)
            }
            sortEntries()
        }
        _ = loadCredential()
    }

    /// Typed Macs only: no credential, no cache file.
    convenience init(makeBackend: @escaping @MainActor (MacHost) -> any MacBackend) {
        self.init(
            makeBackend: makeBackend,
            credentialStore: InMemoryCredentialStore(),
            cacheFile: nil,
            makeDirectory: { _ in ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: nil) },
            tailscaleInterfaceUp: { true },
            now: Date.init,
            calendar: .current
        )
    }

    static func live() -> HostDirectory {
        HostDirectory(
            // Windows restoring at once share one in-flight mint per Mac and surface (CONTEXT D-02).
            makeBackend: { BrokeredMacBackend(inner: LiveMacBackend(host: $0), host: $0, broker: .shared) },
            credentialStore: KeychainCredentialStore(),
            cacheFile: HostCacheFile(url: HostCacheFile.defaultURL),
            makeDirectory: { LiveTailscaleDirectory(credential: $0) },
            tailscaleInterfaceUp: { TailscaleInterface.isUp() },
            now: Date.init,
            calendar: .current,
            setupDefaults: .standard
        )
    }

    /// Demo Mode (STORE-03, CONTEXT D-06): only scripted and in-memory seams, so it makes no network request, reads and
    /// writes no Keychain item and no host cache. The fake credential only lets the Tailscale listing path run.
    static func demo() -> HostDirectory {
        let credentials = InMemoryCredentialStore()
        try? credentials.save(StoredCredential(credential: .oauthClient(id: "demo", secret: "demo"), expiresAt: nil, expirySource: nil))
        return HostDirectory(
            makeBackend: { DemoMac.backend(for: $0) },
            credentialStore: credentials,
            cacheFile: nil,
            makeDirectory: { _ in DemoMac.directory },
            tailscaleInterfaceUp: { true },
            now: Date.init,
            calendar: .current,
            isDemo: true
        )
    }

    // MARK: Typed Macs

    func addTyped(_ raw: String) throws(TypedHostError) {
        let host: MacHost
        do {
            host = try MacHost(raw)
        } catch MacHostError.empty {
            throw .empty
        } catch {
            throw .invalid
        }
        guard !entries.contains(where: { $0.id == host.fqdn }) else { throw .duplicate }
        entries.append(HostEntry(host: host, source: .typed, phase: .checking(lastKnown: nil), sessions: [],
                                 desktopAlways: false, seenPortty: false))
        sortEntries()
        saveCache()
        Task {
            await probe([host.fqdn])
            saveCache()
        }
    }

    func removeTyped(_ fqdn: String) {
        entries.removeAll { $0.id == fqdn && $0.source == .typed }
        saveCache()
    }

    // MARK: Refresh

    /// Re-lists Tailscale devices when a credential is stored, then probes every Mac (typed ones always). Each entry
    /// updates in place as its own probe returns.
    func refresh() async {
        refreshInterface()
        await refreshTailscale()
        guard !Task.isCancelled else { return }
        await probe(entries.map(\.id))
        guard !Task.isCancelled else { return }
        refreshedAt = now()
        saveCache()
    }

    func checkAgain(_ fqdn: String) async {
        guard let index = entries.firstIndex(where: { $0.id == fqdn }) else { return }
        let previous = entries[index].phase
        entries[index].phase = .checking(lastKnown: entries[index].state)
        await probe([fqdn])
        // A cancelled check says nothing about the Mac.
        if let index = entries.firstIndex(where: { $0.id == fqdn }), entries[index].isChecking {
            entries[index].phase = previous
        }
        saveCache()
    }

    func backend(for host: MacHost) -> any MacBackend {
        makeBackend(host)
    }

    /// Re-reads the interface; assigns only on change, so every window calling it on activation is harmless.
    func refreshInterface() {
        let up = tailscaleInterfaceUp()
        if up != tailscaleUp { tailscaleUp = up }
    }

    /// The checklist's facts, in host-list order.
    var answers: [MacAnswer] {
        entries.map {
            MacAnswer(displayName: $0.host.displayName, state: $0.state, isChecking: $0.isChecking,
                      sessionCount: $0.sessions.count, desktopAlways: $0.desktopAlways, seenPortty: $0.seenPortty)
        }
    }

    private func refreshTailscale() async {
        guard let stored = loadCredential() else { return }
        let directory = directory(for: stored.credential)
        isLoadingFirstList = entries.isEmpty
        defer { isLoadingFirstList = false }
        do {
            let hosts = TailscaleDeviceList.macCandidates(try await directory.devices()).hosts
            // Removed or replaced while the list loaded: this list belongs to the old credential (WR-05).
            guard tailscale?.credential == stored.credential else { return }
            merge(hosts)
            credentialRejected = false
            refreshFailed = false
        } catch TailscaleDirectoryError.credentialRejected {
            guard tailscale?.credential == stored.credential else { return }
            credentialRejected = true
        } catch {
            guard !Task.isCancelled else { return }
            Self.log.error("device list failed: \(String(describing: type(of: error)), privacy: .public)")
            refreshFailed = true
        }
        recomputeBanner()
    }

    /// Adds newly listed Macs and drops Tailscale-found Macs the list no longer has. Typed Macs always stay, and a
    /// Mac found both ways stays one (typed) row.
    private func merge(_ hosts: [MacHost]) {
        let listed = Set(hosts.map(\.fqdn))
        entries.removeAll { $0.source == .tailscale && !listed.contains($0.id) }
        for host in hosts where !entries.contains(where: { $0.id == host.fqdn }) {
            entries.append(HostEntry(host: host, source: .tailscale, phase: .checking(lastKnown: nil), sessions: [],
                                     desktopAlways: false, seenPortty: false))
        }
        sortEntries()
    }

    private func directory(for credential: TailscaleCredential) -> any TailscaleDirectory {
        if let tailscale, tailscale.credential == credential { return tailscale.directory }
        let directory = makeDirectory(credential)
        tailscale = (credential, directory)
        return directory
    }

    // MARK: Probes

    private struct ProbeResult: Sendable {
        let state: HostState
        let probe: MacProbe?
        let answeredAsPortty: Bool
    }

    /// A sliding window of at most `maxConcurrentProbes`.
    private func probe(_ ids: [String]) async {
        var pending = ids.compactMap { id in entries.first { $0.id == id }.map { (id, makeBackend($0.host)) } }[...]
        let interfaceUp = tailscaleInterfaceUp
        let delay = interfaceReReadDelay
        let run: @Sendable (String, any MacBackend) async -> (String, ProbeResult?) = { id, backend in
            (id, await Self.probe(backend, interfaceUp: interfaceUp, reReadDelay: delay))
        }
        await withTaskGroup(of: (String, ProbeResult?).self) { group in
            for _ in 0..<Self.maxConcurrentProbes {
                guard let (id, backend) = pending.popFirst() else { break }
                group.addTask { await run(id, backend) }
            }
            for await (id, result) in group {
                if let result { apply(result, to: id) }
                if !Task.isCancelled, let (id, backend) = pending.popFirst() {
                    group.addTask { await run(id, backend) }
                }
            }
        }
        refreshInterface()
    }

    /// nil when the probe was cancelled, which says nothing about the Mac.
    private nonisolated static func probe(
        _ backend: any MacBackend, interfaceUp: @Sendable () -> Bool, reReadDelay: Duration
    ) async -> ProbeResult? {
        let outcome: Result<MacProbe, MacBackendError>
        do {
            outcome = .success(try await backend.probe())
        } catch let error as MacBackendError {
            outcome = .failure(error)
        } catch is CancellationError {
            return nil
        } catch {
            log.error("probe failed: \(String(describing: type(of: error)), privacy: .public)")
            outcome = .failure(.unreachable(.other(0)))
        }
        if case .failure(.unreachable(.cancelled)) = outcome { return nil }
        if Task.isCancelled { return nil }
        var up = interfaceUp()
        switch outcome {
        case .failure(.unreachable(.dns)), .failure(.unreachable(.offline)):
            if up {
                // One reading was seen stale on iPhone ("up" with the VPN off) right after a DNS failure (02-08 A6).
                try? await Task.sleep(for: reReadDelay)
                if Task.isCancelled { return nil }
                up = interfaceUp()
            }
        default:
            break
        }
        let answeredAsPortty = switch outcome {
        case .success, .failure(.otherAccount): true
        default: false
        }
        return ProbeResult(state: HostStateMapper.map(outcome, tailscaleInterfaceUp: up), probe: try? outcome.get(),
                           answeredAsPortty: answeredAsPortty)
    }

    private func apply(_ result: ProbeResult, to id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries[index]
        entry.phase = .resolved(result.state)
        if result.answeredAsPortty { entry.seenPortty = true }
        if let probe = result.probe {
            entry.sessions = probe.sessions.map { CachedSession(id: $0.id, name: $0.name) }
            entry.desktopAlways = probe.desktopAlways
            if !isSetUp, !probe.sessions.isEmpty || probe.desktopAlways {
                isSetUp = true
                setupDefaults?.set(true, forKey: Self.setUpKey)
            }
        } else {
            // A refusal maps to Nothing shared too; without a 200 the desktop flag is unknown (RESEARCH Pitfall 6).
            entry.desktopAlways = false
        }
        entries[index] = entry
    }

    // MARK: Credential

    /// Checks the credential with a real device list before anything is saved; a replaced credential stays stored
    /// until the new one is accepted.
    func connect(_ new: TailscaleCredential, manualExpiryDays: Int?) async throws(ConnectError) {
        let directory = makeDirectory(new)
        let hosts: [MacHost]
        do {
            hosts = TailscaleDeviceList.macCandidates(try await directory.devices()).hosts
        } catch TailscaleDirectoryError.credentialRejected {
            throw .rejected
        } catch {
            throw Task.isCancelled ? .cancelled : .unreachable
        }

        var expiresAt: Date?
        var expirySource: ExpirySource?
        if case .apiKey = new {
            do {
                expiresAt = try await directory.keyExpiry()
                expirySource = expiresAt == nil ? nil : .lookup
            } catch TailscaleDirectoryError.credentialRejected {
                throw .rejected
            } catch {
                guard !Task.isCancelled else { throw .cancelled }
                // The lookup is optional (02-SPIKE-RESULTS A2): ask for the days instead.
                Self.log.info("key expiry lookup failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            if expiresAt == nil {
                // Tailscale API keys last 1 to 90 days.
                guard let days = manualExpiryDays, (1...90).contains(days),
                      let date = calendar.date(byAdding: .day, value: days, to: now())
                else { throw .needsExpiryDays }
                expiresAt = date
                expirySource = .manual
            }
        }

        guard !Task.isCancelled else { throw .cancelled }
        let stored = StoredCredential(credential: new, expiresAt: expiresAt, expirySource: expirySource)
        do {
            try credentialStore.save(stored)
        } catch {
            Self.log.error("credential save failed: \(String(describing: error), privacy: .public)") // sec02-allow: CredentialStoreError is locked or an OSStatus code, never the credential
            throw .storeFailed
        }
        tailscale = (new, directory)
        credentialRejected = false
        refreshFailed = false
        setSummary(stored)
        let known = Set(entries.map(\.id))
        merge(hosts)
        saveCache()
        let added = entries.map(\.id).filter { !known.contains($0) }
        Task {
            await probe(added)
            saveCache()
        }
    }

    /// Tailscale-found Macs leave; typed Macs stay. A store failure leaves everything as it was.
    func removeCredential() throws {
        try credentialStore.delete()
        tailscale = nil
        credentialRejected = false
        refreshFailed = false
        setSummary(nil)
        entries.removeAll { $0.source == .tailscale }
        saveCache()
    }

    /// nil when nothing is stored or the store can't be read now (locked before first unlock is transient, never
    /// "key expired"); the summary and banner then stay as they were.
    private func loadCredential() -> StoredCredential? {
        do {
            let stored = try credentialStore.load()
            setSummary(stored)
            if stored == nil { tailscale = nil }
            return stored
        } catch {
            Self.log.error("credential load failed: \(String(describing: error), privacy: .public)") // sec02-allow: CredentialStoreError is locked or an OSStatus code, never the credential
            return nil
        }
    }

    private func setSummary(_ stored: StoredCredential?) {
        credential = stored.map { stored in
            CredentialSummary(
                kind: stored.credential.kind,
                clientIDSuffix: stored.credential.clientIDSuffix,
                expiry: stored.expiresAt.map { KeyExpiry.status(expiresAt: $0, now: now(), calendar: calendar) }
            )
        }
        recomputeBanner()
    }

    private func recomputeBanner() {
        guard let credential else {
            credentialBanner = nil
            return
        }
        if credentialRejected {
            credentialBanner = .expired
            return
        }
        credentialBanner = switch credential.expiry {
        case .expired: .expired
        case .expiringSoon(let days): .expiring(days)
        case .ok, nil: nil
        }
    }

    // MARK: Cache and order

    private func sortEntries() {
        entries.sort { ($0.host.displayName, $0.id) < ($1.host.displayName, $1.id) }
    }

    private func saveCache() {
        guard let cacheFile else { return }
        let hosts = entries.map {
            HostRecord(fqdn: $0.id, source: $0.source, lastState: $0.state, seenPortty: $0.seenPortty,
                       desktopAlways: $0.desktopAlways, sessions: $0.sessions)
        }
        do {
            try cacheFile.save(HostCache(refreshedAt: refreshedAt, hosts: hosts))
        } catch {
            Self.log.error("host cache save failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
