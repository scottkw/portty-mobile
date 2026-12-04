import Foundation

/// The modifier state of one hardware key press, as the DOM KeyboardEvent carries it.
public struct KeyMods: Equatable, Sendable {
    public var shift: Bool
    public var ctrl: Bool
    public var alt: Bool
    public var meta: Bool
    public var caps: Bool

    public init(shift: Bool = false, ctrl: Bool = false, alt: Bool = false, meta: Bool = false, caps: Bool = false) {
        self.shift = shift
        self.ctrl = ctrl
        self.alt = alt
        self.meta = meta
        self.caps = caps
    }
}
