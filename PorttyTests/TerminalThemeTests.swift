import CoreText
import Foundation
import PorttyKit
import SwiftTerm
import Testing
import UIKit
@testable import Portty

@MainActor
@Suite("TerminalThemeTests")
struct TerminalThemeTests {
    /// A private defaults suite, removed when `body` returns.
    private func withDefaults(_ body: (UserDefaults) -> Void) {
        let name = "TerminalThemeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }

    @Test func bundledFontRegistersAndIsHarmlessTwice() {
        TerminalTheme.registerBundledFonts()
        TerminalTheme.registerBundledFonts()
        #expect(UIFont.familyNames.contains("Portty Symbols Subset"))
    }

    @Test func fallbackClaimsPowerlineAndNotFontLogos() {
        TerminalTheme.registerBundledFonts()
        let provider = NerdSymbolsFallback.shared
        #expect(provider.placementPolicy(for: Unicode.Scalar(0xE0B0)!) != nil)
        #expect(provider.placementPolicy(for: Unicode.Scalar(0x41)!) == nil)
        for cp in 0xF300...0xF385 {
            #expect(provider.placementPolicy(for: Unicode.Scalar(cp)!) == nil)
        }
    }

    @Test func fallbackFontIsMemoizedPerSize() throws {
        TerminalTheme.registerBundledFonts()
        let a = try #require(NerdSymbolsFallback.shared.fallbackFont(forPointSize: 14))
        let b = try #require(NerdSymbolsFallback.shared.fallbackFont(forPointSize: 14))
        #expect(a === b)
    }

    @Test func effectiveSizeRule() {
        withDefaults { d in
            #expect(TerminalFontSize.effectiveSize(macSize: 13, defaults: d) == 13)
            #expect(TerminalFontSize.effectiveSize(macSize: nil, defaults: d) == 14)
            #expect(TerminalFontSize.effectiveSize(macSize: 40, defaults: d) == 32)
            #expect(TerminalFontSize.effectiveSize(macSize: 6, defaults: d) == 8)
            TerminalFontSize.setDeviceSize(20, defaults: d)
            #expect(TerminalFontSize.effectiveSize(macSize: 13, defaults: d) == 20)
            TerminalFontSize.setDeviceSize(50, defaults: d)
            #expect(TerminalFontSize.deviceSize(defaults: d) == 32)
            TerminalFontSize.clearDeviceSize(defaults: d)
            #expect(TerminalFontSize.deviceSize(defaults: d) == nil)
            #expect(TerminalFontSize.effectiveSize(macSize: 13, defaults: d) == 13)
        }
    }

    @Test func unavailableFamilyGivesTheSystemMonospacedFont() {
        let expected = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        #expect(TerminalTheme.font(macFamily: "MesloLGS NF", size: 14) == expected)
        #expect(TerminalTheme.font(macFamily: "", size: 14) == expected)
        #expect(TerminalTheme.font(macFamily: nil, size: 14) == expected)
    }

    @Test func installedFamilyIsUsed() {
        let font = TerminalTheme.font(macFamily: "Menlo", size: 12)
        #expect(font.familyName == "Menlo")
        #expect(font.pointSize == 12)
    }

    @Test func paletteFollowsAppearance() {
        #expect(TerminalTheme.palette(for: .dark) == .dark)
        #expect(TerminalTheme.palette(for: .light) == .light)
        #expect(TerminalTheme.palette(for: .unspecified) == .light)
    }

    @Test func applyInstallsBackgroundAndFallback() {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        TerminalTheme.apply(.dark, to: view)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        view.nativeBackgroundColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        #expect(abs(r - 0x1C / 255.0) < 0.002 && abs(g - 0x1C / 255.0) < 0.002 && abs(b - 0x1E / 255.0) < 0.002)
        #expect(view.glyphFallbackProvider === NerdSymbolsFallback.shared)
    }
}
