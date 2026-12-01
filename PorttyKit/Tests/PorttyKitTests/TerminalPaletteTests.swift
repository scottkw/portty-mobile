import Testing

@testable import PorttyKit

@Suite("TerminalPaletteTests")
struct TerminalPaletteTests {
    @Test func bothPalettesHaveSixteenAnsiColours() {
        #expect(TerminalPalette.light.ansi.count == 16)
        #expect(TerminalPalette.dark.ansi.count == 16)
    }

    @Test func hexParsesToUnitComponents() {
        let c = RGBA(hex: "#FF7B72")
        #expect(c == RGBA(r: 255.0 / 255, g: 123.0 / 255, b: 114.0 / 255, a: 1))
        #expect(RGBA(hex: "1C1C1E", alpha: 0.5).a == 0.5)
    }

    // Values copied from the Mac web viewer's terminalPalettes.ts.
    @Test func keyValuesMatchTheMacWebViewer() {
        #expect(TerminalPalette.light.background == RGBA(hex: "#FFFFFF"))
        #expect(TerminalPalette.dark.background == RGBA(hex: "#1C1C1E"))
        #expect(TerminalPalette.dark.ansi[1] == RGBA(hex: "#FF7B72"))
        #expect(TerminalPalette.light.ansi[15] == RGBA(hex: "#8E8E93"))
        #expect(TerminalPalette.light.foreground == RGBA(hex: "#1D1D1F"))
        #expect(TerminalPalette.dark.ansi[15] == RGBA(hex: "#FFFFFF"))
        #expect(TerminalPalette.light.selectionBackground == RGBA(hex: "#0063CC", alpha: 0.25))
        #expect(TerminalPalette.dark.selectionBackground == RGBA(hex: "#4DA3FF", alpha: 0.35))
    }

    @Test func chromeFollowsBackgroundLuminance() {
        #expect(TerminalPalette.dark.prefersDarkChrome)
        #expect(!TerminalPalette.light.prefersDarkChrome)
    }

    @Test func luminanceEndpoints() {
        #expect(RGBA(hex: "#FFFFFF").relativeLuminance == 1)
        #expect(RGBA(hex: "#000000").relativeLuminance == 0)
    }
}
