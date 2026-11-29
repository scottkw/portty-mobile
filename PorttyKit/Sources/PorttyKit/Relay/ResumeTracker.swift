import Foundation

/// Client-side resume offset, in the Mac's unit: bytes of whole output frames, type byte included
/// (scrollback.go lines 29-60). Rules from hub.go lines 1865-1909 and relayClient.ts lines 442-445 and 556-575.
public struct ResumeTracker: Sendable, Equatable {
    public private(set) var offset: UInt64 = 0
    public private(set) var isValid = false

    public init() {}

    public enum Effect: Equatable, Sendable {
        case none
        /// A full replay arrived after the emulator already rendered: clear it before feeding the replay.
        case resetEmulator
        /// The offset meta arrived: replay is done and the offset is the ring end.
        case replayComplete
    }

    /// `hasRendered` is whether the emulator already holds output from an earlier connection.
    public mutating func apply(_ frame: ServerFrame, hasRendered: Bool) -> Effect {
        switch frame {
        case .output(let payload):
            // Replay chunks arrive while invalid and are not counted.
            guard isValid else { return .none }
            let (sum, overflow) = offset.addingReportingOverflow(UInt64(payload.count) + 1)
            if overflow { isValid = false } else { offset = sum }
            return .none
        case .meta(let meta):
            var effect = Effect.none
            if let mode = meta.replay {
                isValid = false
                if mode == .full && hasRendered { effect = .resetEmulator }
            }
            if let base = meta.offset {
                offset = base
                isValid = true
                effect = .replayComplete
            }
            return effect
        case .grid, .title, .pong, .preview, .unknown:
            return .none
        }
    }

    /// Call when a meta frame failed to decode: the offset can no longer be trusted.
    public mutating func invalidate() { isValid = false }

    public var resumeQuery: String? { isValid ? "resume=\(offset)" : nil }
}
