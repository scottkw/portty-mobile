import Foundation
import Synchronization

/// A clock that only moves when a test says so. Sleepers park on a stored continuation, so an actor that
/// waits through this clock never touches real time. `uptime()` is the matching elapsed-time source.
struct ManualClock: Clock {
    struct Instant: InstantProtocol {
        var offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Sleeper {
        let id: Int
        let deadline: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct Storage {
        var now: Duration = .zero
        var nextID = 0
        var sleepers: [Sleeper] = []
        /// Sleep calls whose task was cancelled before they parked.
        var cancelled: Set<Int> = []
    }

    private enum Parked { case resume, fail, parked }

    private final class Core: Sendable {
        let storage = Mutex(Storage())
    }

    private let core = Core()

    var now: Instant { Instant(offset: uptime()) }
    var minimumResolution: Duration { .zero }

    func uptime() -> Duration { core.storage.withLock { $0.now } }
    var sleeperCount: Int { core.storage.withLock { $0.sleepers.count } }

    func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        let id = core.storage.withLock { storage -> Int in
            storage.nextID += 1
            return storage.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let action = core.storage.withLock { storage -> Parked in
                    if storage.cancelled.remove(id) != nil { return .fail }
                    if deadline.offset <= storage.now { return .resume }
                    storage.sleepers.append(Sleeper(id: id, deadline: deadline.offset, continuation: continuation))
                    return .parked
                }
                switch action {
                case .resume: continuation.resume()
                case .fail: continuation.resume(throwing: CancellationError())
                case .parked: break
                }
            }
        } onCancel: {
            let parked = core.storage.withLock { storage -> CheckedContinuation<Void, any Error>? in
                if let index = storage.sleepers.firstIndex(where: { $0.id == id }) {
                    return storage.sleepers.remove(at: index).continuation
                }
                storage.cancelled.insert(id)
                return nil
            }
            parked?.resume(throwing: CancellationError())
        }
    }

    /// Moves time forward one sleeper deadline at a time, letting the woken code run (and park again) between
    /// steps, so a 1 s ticker sees every tick.
    func advance(by duration: Duration) async {
        // Let a sleeper that is about to park register first, or its deadline would count from the new time.
        await settle()
        let target = uptime() + duration
        while true {
            let due = core.storage.withLock { storage -> [Sleeper] in
                guard let next = storage.sleepers.filter({ $0.deadline <= target }).map(\.deadline).min() else { return [] }
                storage.now = max(storage.now, next)
                return takeDue(&storage)
            }
            if due.isEmpty { break }
            for sleeper in due { sleeper.continuation.resume() }
            await settle()
        }
        core.storage.withLock { $0.now = target }
        await settle()
    }

    /// Moves time forward at once, as a device sleep would: no tick sees the instants in between.
    func jump(by duration: Duration) async {
        await settle()
        let due = core.storage.withLock { storage -> [Sleeper] in
            storage.now += duration
            return takeDue(&storage)
        }
        for sleeper in due { sleeper.continuation.resume() }
        await settle()
    }

    /// Lets tasks woken by the last step run. Real time is used once so cross-actor hops complete.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
        try? await ContinuousClock().sleep(for: .milliseconds(3))
    }

    private func takeDue(_ storage: inout Storage) -> [Sleeper] {
        let ready = storage.sleepers.filter { $0.deadline <= storage.now }.sorted { ($0.deadline, $0.id) < ($1.deadline, $1.id) }
        storage.sleepers.removeAll { $0.deadline <= storage.now }
        return ready
    }
}
