import Foundation
import Testing
@testable import PorttyKit

/// Mints that hold until released, counted per surface: stands in for a Mac answering slowly.
actor GatedMints {
    private var count = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    private var failNext: MacBackendError?

    var mints: Int { count }
    var waiting: Int { held.count }

    func failNextMint(_ error: MacBackendError) { failNext = error }

    func mint() async throws -> Capability {
        count += 1
        let n = count
        await withCheckedContinuation { held.append($0) }
        if let error = failNext {
            failNext = nil
            throw error
        }
        return Capability(token: "cap-\(n)")
    }

    func release() {
        for waiter in held { waiter.resume() }
        held = []
    }
}

/// The inner backend for BrokeredMacBackend: gated mints for both kinds, nothing else.
struct GatedBackend: MacBackend {
    let gate: GatedMints

    func probe() async throws -> MacProbe { throw MacBackendError.unsupported("probe") }
    func mintSessionCap(sessionID: String) async throws -> Capability { try await gate.mint() }
    func mintDesktopCap() async throws -> Capability { try await gate.mint() }
    func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
        throw MacBackendError.unsupported("openTerminal")
    }
    func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
        throw MacBackendError.unsupported("openDesktopSignal")
    }
}

@Suite("CapabilityBrokerTests")
struct CapabilityBrokerTests {
    static let host = try! MacHost("studio.example")

    /// Waits until `n` mints are held, then gives late joiners time to reach the broker before the release.
    private func hold(_ gate: GatedMints, _ n: Int) async throws {
        for _ in 0..<200 where await gate.waiting < n { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await gate.waiting == n)
        try await Task.sleep(for: .milliseconds(200))
    }

    @Test func concurrentMintsCoalesce() async throws {
        let gate = GatedMints()
        let backend = BrokeredMacBackend(inner: GatedBackend(gate: gate), host: Self.host, broker: CapabilityBroker())
        let tokens = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<5 { group.addTask { try await backend.mintSessionCap(sessionID: "s1").token } }
            try await hold(gate, 1)
            await gate.release()
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(await gate.mints == 1)
        #expect(tokens == Array(repeating: "cap-1", count: 5))
    }

    @Test func sequentialMintsAreNotCached() async throws {
        let gate = GatedMints()
        let backend = BrokeredMacBackend(inner: GatedBackend(gate: gate), host: Self.host, broker: CapabilityBroker())
        for expected in ["cap-1", "cap-2"] {
            async let token = backend.mintSessionCap(sessionID: "s1").token
            try await hold(gate, 1)
            await gate.release()
            #expect(try await token == expected)
        }
        #expect(await gate.mints == 2)
    }

    @Test func differentSurfacesAreSeparate() async throws {
        let gate = GatedMints()
        let backend = BrokeredMacBackend(inner: GatedBackend(gate: gate), host: Self.host, broker: CapabilityBroker())
        async let a = backend.mintSessionCap(sessionID: "s1").token
        async let b = backend.mintSessionCap(sessionID: "s2").token
        async let d = backend.mintDesktopCap().token
        try await hold(gate, 3)
        await gate.release()
        let tokens = try await Set([a, b, d])
        #expect(tokens.count == 3)
        #expect(await gate.mints == 3)
    }

    @Test func otherHostsAreSeparate() async throws {
        let gate = GatedMints()
        let broker = CapabilityBroker()
        let one = BrokeredMacBackend(inner: GatedBackend(gate: gate), host: Self.host, broker: broker)
        let two = BrokeredMacBackend(inner: GatedBackend(gate: gate), host: try MacHost("attic.example"), broker: broker)
        async let a = one.mintDesktopCap().token
        async let b = two.mintDesktopCap().token
        try await hold(gate, 2)
        await gate.release()
        #expect(try await a != b)
    }

    @Test func failureReachesAllWaitersThenRetries() async throws {
        let gate = GatedMints()
        let backend = BrokeredMacBackend(inner: GatedBackend(gate: gate), host: Self.host, broker: CapabilityBroker())
        await gate.failNextMint(.notShared)
        let failures = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    do {
                        _ = try await backend.mintSessionCap(sessionID: "s1")
                        return false
                    } catch {
                        return error as? MacBackendError == .notShared
                    }
                }
            }
            try? await hold(gate, 1)
            await gate.release()
            return await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }
        #expect(failures == 3)
        async let retry = backend.mintSessionCap(sessionID: "s1").token
        try await hold(gate, 1)
        await gate.release()
        #expect(try await retry == "cap-2")
        #expect(await gate.mints == 2)
    }

    @Test func otherCallsPassThrough() async throws {
        let stub = StubMacBackend([.connecting()])
        let backend = BrokeredMacBackend(inner: stub, host: Self.host, broker: CapabilityBroker())
        let cap = try await backend.mintSessionCap(sessionID: "s1")
        #expect(try await backend.sessionInfo(sessionID: "s1", cap: cap) == StubAttempt.writable)
        #expect(try await backend.pluginConfig(cap: cap) == nil)
        _ = try await backend.openTerminal(sessionID: "s1", cap: cap, resume: 7)
        #expect(await stub.summary == ["mint", "info cap-1", "font cap-1", "open cap-1"])
        #expect(await stub.resumes == [7])
        await #expect(throws: MacBackendError.unsupported("probe")) { try await backend.probe() }
        await #expect(throws: MacBackendError.unsupported("openDesktopSignal")) {
            try await backend.openDesktopSignal(cap: cap)
        }
        await #expect(throws: MacBackendError.unsupported("mintDesktopCap")) { try await backend.mintDesktopCap() }
    }
}
