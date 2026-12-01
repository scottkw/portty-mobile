import Foundation

/// Which pastes the Mac has acknowledged. The Mac reads a socket's frames in order and answers each ping
/// with a pong, so the pong to the ping sent after a paste proves it read every paste frame
/// (relayClient.ts DEBT-05). Counters are per socket: `socketClosed` resets them.
public struct PasteTracker: Sendable, Equatable {
    private var pingsSent = 0
    private var pongsReceived = 0
    /// Paste id to the index of the ping that acknowledges it.
    private var awaiting: [Int: Int] = [:]

    public init() {}

    /// Counts a ping and returns its 1-based index.
    public mutating func pingSent() -> Int {
        pingsSent += 1
        return pingsSent
    }

    public mutating func awaitAck(pasteID: Int, pingIndex: Int) {
        awaiting[pasteID] = pingIndex
    }

    /// Paste ids the Mac has now read, oldest first.
    public mutating func pong() -> [Int] {
        pongsReceived += 1
        let delivered = awaiting.filter { $0.value <= pongsReceived }.keys.sorted()
        for id in delivered { awaiting[id] = nil }
        return delivered
    }

    /// Paste ids that were still unacknowledged when the socket closed: they may have been cut short.
    public mutating func socketClosed() -> [Int] {
        let cutShort = awaiting.keys.sorted()
        self = PasteTracker()
        return cutShort
    }
}
