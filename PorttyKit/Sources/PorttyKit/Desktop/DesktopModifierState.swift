import Foundation

/// The desktop key row's modifiers. Not the terminal's KeyModifierState: that encodes terminal bytes, these become
/// KeyboardEvent codes the page encodes (RESEARCH Finding 9).
public struct DesktopModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let ctrl = DesktopModifiers(rawValue: 1 << 0)
    public static let opt = DesktopModifiers(rawValue: 1 << 1)
    public static let cmd = DesktopModifiers(rawValue: 1 << 2)

    /// The page's wire names (the codes createPhoneInput takes), in the order they go down.
    public var codes: [String] { [] }
}

/// One-shot Ctrl, Opt and Cmd (CONTEXT D-13).
public struct DesktopModifierState: Sendable, Equatable {
    public private(set) var armed: DesktopModifiers = []

    public init() {}

    public var ctrl: Bool { armed.contains(.ctrl) }
    public var opt: Bool { armed.contains(.opt) }
    public var cmd: Bool { armed.contains(.cmd) }

    public mutating func toggle(_ modifier: DesktopModifiers) {}

    public mutating func consume() -> DesktopModifiers { [] }
}
