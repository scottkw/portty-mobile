import Foundation

/// A colour in unit components (0...1). Foundation only, so the palettes stay testable without UIKit.
public struct RGBA: Sendable, Equatable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    /// `#RRGGBB` or `RRGGBB`. Only called with compile-time constants, so a malformed value is a programmer error and traps.
    public init(hex: String, alpha: Double = 1) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            preconditionFailure("RGBA(hex:) needs #RRGGBB, got \(hex)")
        }
        self.init(
            r: Double((value >> 16) & 0xFF) / 255,
            g: Double((value >> 8) & 0xFF) / 255,
            b: Double(value & 0xFF) / 255,
            a: alpha)
    }

    /// WCAG relative luminance (0 black ... 1 white); alpha is ignored.
    public var relativeLuminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}

/// A terminal colour scheme. ANSI order is black, red, green, yellow, blue, magenta, cyan, white, then the eight bright ones.
public struct TerminalPalette: Sendable, Equatable {
    public let background: RGBA
    public let foreground: RGBA
    public let cursor: RGBA
    public let cursorAccent: RGBA
    public let selectionBackground: RGBA
    public let ansi: [RGBA]

    /// UI-SPEC chrome rule: the toolbar colour scheme follows the terminal background's luminance.
    public var prefersDarkChrome: Bool { background.relativeLuminance < 0.5 }

    /// Copied verbatim from the Mac web viewer's `LIGHT_PALETTE` (frontend/src/lib/terminalPalettes.ts).
    /// The Mac serves no theme to peer devices; its own viewer in peer mode picks this or `dark` by system appearance (App.tsx:274).
    public static let light = TerminalPalette(
        background: RGBA(hex: "#FFFFFF"),
        foreground: RGBA(hex: "#1D1D1F"),
        cursor: RGBA(hex: "#1D1D1F"),
        cursorAccent: RGBA(hex: "#FFFFFF"),
        selectionBackground: RGBA(hex: "#0063CC", alpha: 0.25),
        ansi: [
            "#1D1D1F", "#CF222E", "#1A7F37", "#9A6700", "#0969DA", "#8250DF", "#1B7C83", "#636366",
            "#6E6E73", "#A40E26", "#116329", "#7D4E00", "#0550AE", "#6639BA", "#0F5E64", "#8E8E93",
        ].map { RGBA(hex: $0) })

    /// Copied verbatim from the Mac web viewer's `DARK_PALETTE` (same file).
    public static let dark = TerminalPalette(
        background: RGBA(hex: "#1C1C1E"),
        foreground: RGBA(hex: "#D8D8DC"),
        cursor: RGBA(hex: "#D8D8DC"),
        cursorAccent: RGBA(hex: "#1C1C1E"),
        selectionBackground: RGBA(hex: "#4DA3FF", alpha: 0.35),
        ansi: [
            "#48484A", "#FF7B72", "#7EE787", "#E3B341", "#79C0FF", "#D2A8FF", "#76E3EA", "#D8D8DC",
            "#8E8E93", "#FFA198", "#A6F4B0", "#F2CC60", "#A5D6FF", "#E2C5FF", "#B3F0FF", "#FFFFFF",
        ].map { RGBA(hex: $0) })
}
