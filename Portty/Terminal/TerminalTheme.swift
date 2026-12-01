import CoreText
import Foundation
import OSLog
import PorttyKit
import SwiftTerm
import UIKit

/// The terminal's look: font resolution, the bundled Nerd Font symbols fallback and the Mac web viewer's palettes.
enum TerminalTheme {
    private static let log = Logger(subsystem: "app.portty.mobile", category: "terminal-theme")
    static let symbolsResource = "SymbolsNerdFontMono-Subset"

    static var symbolsURL: URL? { Bundle.main.url(forResource: symbolsResource, withExtension: "ttf") }

    /// Registers the bundled symbols font for this process. Info.plist is generated, so UIAppFonts is not available.
    /// Safe to call repeatedly; an already-registered result is not an error.
    static func registerBundledFonts() {
        guard let url = symbolsURL else {
            log.error("bundled symbols font missing from the app bundle")
            return
        }
        var error: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error), let cfError = error?.takeRetainedValue() {
            let code = CFErrorGetCode(cfError)
            if code != CTFontManagerError.alreadyRegistered.rawValue {
                log.error("symbols font registration failed: domain \(CFErrorGetDomain(cfError) as String, privacy: .public) code \(code, privacy: .public)")
            }
        }
    }

    /// The Mac's family when iOS has it, else SF Mono (the Mac's own default). Glyph gaps are filled by `NerdSymbolsFallback`.
    static func font(macFamily: String?, size: Int) -> UIFont {
        let pt = CGFloat(size)
        if let family = macFamily, !family.isEmpty, UIFont.familyNames.contains(family) {
            return UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: family]), size: pt)
        }
        return UIFont.monospacedSystemFont(ofSize: pt, weight: .regular)
    }

    /// The Mac web viewer's own rule: dark palette in dark mode, light otherwise.
    static func palette(for style: UIUserInterfaceStyle) -> TerminalPalette {
        style == .dark ? .dark : .light
    }

    @MainActor
    static func apply(_ palette: TerminalPalette, to view: TerminalView) {
        view.installColors(palette.ansi.map(swiftTermColor))
        view.nativeBackgroundColor = UIColor(palette.background)
        view.nativeForegroundColor = UIColor(palette.foreground)
        view.caretColor = UIColor(palette.cursor)
        view.caretTextColor = UIColor(palette.cursorAccent)
        // UI-SPEC accent rule 4: selection uses the system tint, not the palette's selectionBackground.
        view.selectedTextBackgroundColor = UIColor.tintColor.withAlphaComponent(0.3)
        view.selectionHandleColor = UIColor.tintColor
        view.glyphFallbackProvider = NerdSymbolsFallback.shared
    }

    private static func swiftTermColor(_ c: RGBA) -> SwiftTerm.Color {
        SwiftTerm.Color(red8: UInt16((c.r * 255).rounded()), green8: UInt16((c.g * 255).rounded()), blue8: UInt16((c.b * 255).rounded()))
    }
}

extension UIColor {
    fileprivate convenience init(_ c: RGBA) {
        self.init(red: c.r, green: c.g, blue: c.b, alpha: c.a)
    }
}

/// Glyph fallback from the bundled symbols subset, for Powerlevel10k and similar prompt icons.
/// Candidacy is an exact set (SwiftTerm requirement): the font's own private-use glyphs only.
final class NerdSymbolsFallback: TerminalGlyphFallbackProvider, @unchecked Sendable {
    static let shared = NerdSymbolsFallback()

    let generation: UInt64 = 1
    private let descriptor: CTFontDescriptor?
    private let candidates: Set<UInt32>
    // CTFont is not Sendable, so a lock instead of Mutex; guards `fonts` only.
    private let lock = NSLock()
    private var fonts: [CGFloat: CTFont] = [:]

    private init() {
        TerminalTheme.registerBundledFonts()
        let descriptor = TerminalTheme.symbolsURL.flatMap {
            (CTFontManagerCreateFontDescriptorsFromURL($0 as CFURL) as? [CTFontDescriptor])?.first
        }
        self.descriptor = descriptor
        guard let descriptor else {
            candidates = []
            return
        }
        let supported = CTFontCopyCharacterSet(CTFontCreateWithFontDescriptor(descriptor, 12, nil)) as CharacterSet
        var set = Set<UInt32>()
        for range in [0xE000...0xF8FF, 0xF0000...0xFFFFD] {
            for cp in range where Unicode.Scalar(UInt32(cp)).map(supported.contains) == true { set.insert(UInt32(cp)) }
        }
        candidates = set
    }

    func placementPolicy(for scalar: Unicode.Scalar) -> TerminalGlyphPlacementPolicy? {
        guard candidates.contains(scalar.value) else { return nil }
        // Powerline separators (U+E0B0 to U+E0D4) must fill the cell; everything else is an icon.
        return TerminalGlyphPlacementPolicy(placement: (0xE0B0...0xE0D4).contains(scalar.value) ? .stretch : .icon)
    }

    func fallbackFont(forPointSize size: CGFloat) -> CTFont? {
        guard let descriptor else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let hit = fonts[size] { return hit }
        let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        fonts[size] = font
        return font
    }
}

/// One font size per device: a size the user picked wins, else the Mac's, else 14 pt. Stores only an integer point size.
enum TerminalFontSize {
    static let key = "terminal.fontSize"
    /// Written as a literal in the plan so wave-1 plans stayed independent; FitMaths already owns it, so read it from there.
    static let range = FitMaths.fontSizeRange

    static func deviceSize(defaults: UserDefaults = .standard) -> Int? {
        defaults.object(forKey: key) == nil ? nil : clamp(defaults.integer(forKey: key))
    }

    static func setDeviceSize(_ size: Int, defaults: UserDefaults = .standard) {
        defaults.set(clamp(size), forKey: key)
    }

    static func clearDeviceSize(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }

    static func effectiveSize(macSize: Int?, defaults: UserDefaults = .standard) -> Int {
        clamp(deviceSize(defaults: defaults) ?? macSize ?? FitMaths.defaultFontSize)
    }

    private static func clamp(_ size: Int) -> Int { min(max(size, range.lowerBound), range.upperBound) }
}
