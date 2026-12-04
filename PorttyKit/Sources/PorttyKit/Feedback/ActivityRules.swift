import Foundation

/// What a session's activity banner says (UI-SPEC "Activity banner").
public enum ActivityKind: Equatable, Sendable {
    case bell
    case message(String)
    case progressStarted
    case progressComplete
    case progressError(percent: Int?)
    case progressPaused(percent: Int?)
}

/// ConEmu progress states, numbered as SwiftTerm's `ProgressReportState`.
public enum ProgressState: Int, Sendable {
    case remove = 0, set, error, indeterminate, pause
}

/// An OSC 9 payload (the bytes after "9;"), read the way SwiftTerm reads it so the banner and its progress bar agree.
public enum OSC9Payload: Equatable, Sendable {
    case progress(ProgressState, percent: Int?)
    case text(String)
    case ignored

    public static func classify(_ payload: [UInt8]) -> OSC9Payload {
        let text = String(decoding: payload, as: UTF8.self)
        let fields = text.split(separator: ";", omittingEmptySubsequences: false)
        // A one- or two-digit first field is a ConEmu sub-command; only 4 (progress) is used (RESEARCH A4).
        guard fields.count >= 2, (1...2).contains(fields[0].count), fields[0].allSatisfy(\.isASCIIDigit) else {
            return .text(text)
        }
        guard fields[0] == "4", fields[1].count == 1, let raw = Int(fields[1]), let state = ProgressState(rawValue: raw) else {
            return .ignored
        }
        var percent: Int?
        if fields.count >= 3, !fields[2].isEmpty {
            guard let value = Int(fields[2]) else { return .ignored }
            percent = min(max(value, 0), 100)
        } else if state == .set {
            percent = 0
        }
        return .progress(state, percent: state == .remove ? nil : percent)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

public enum ActivityText {
    /// Program text is untrusted (T-04-07): control and format characters (bidi overrides, zero-width) go, and the
    /// result is at most `limit` characters, ending in "..." when cut.
    public static func sanitize(_ text: String, limit: Int = 140) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter {
            let category = $0.properties.generalCategory
            return category != .control && category != .format
        })
        let clean = String(scalars).trimmingCharacters(in: .whitespaces)
        return clean.count <= limit ? clean : String(clean.prefix(limit - 3)) + "..."
    }
}

/// One session's progress reports: a banner on start, error, pause and completion only, never per percent.
public struct ProgressBannerRule: Sendable {
    private var last: ProgressState?
    private var completed = false

    public init() {}

    public mutating func next(_ state: ProgressState, percent: Int?) -> ActivityKind? {
        let previous = last
        last = state == .remove ? nil : state
        switch state {
        case .remove:
            completed = false
            return nil
        case .error:
            return previous == .error ? nil : .progressError(percent: percent)
        case .pause:
            return previous == .pause ? nil : .progressPaused(percent: percent)
        case .set where percent == 100:
            defer { completed = true }
            return completed ? nil : .progressComplete
        case .set, .indeterminate:
            guard previous == nil || completed else { return nil }
            completed = false
            return .progressStarted
        }
    }
}

/// At most one bell banner per session per 5 s (T-04-08).
public struct BellCoalescer<Key: Hashable>: Sendable where Key: Sendable {
    public static var window: Duration { .seconds(5) }
    private var lastPosted: [Key: ContinuousClock.Instant] = [:]

    public init() {}

    public mutating func shouldPost(_ key: Key, at now: ContinuousClock.Instant) -> Bool {
        if let last = lastPosted[key], now - last < Self.window { return false }
        lastPosted[key] = now
        return true
    }
}
