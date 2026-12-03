import PorttyKit
import SwiftUI

/// The desktop screen's trailing toolbar (UI-SPEC Desktop screen layout, CONTEXT D-12): native owns the chrome and the
/// page only carries out its commands.
/// - Compact (iPhone): Sound, Keyboard toggle (plan 03-14), Desktop Options.
/// - Regular (iPad): Show, Send Keys (plan 03-14), Clipboard (plan 03-11), Sound, Keyboard toggle, Desktop Options.
struct DesktopToolbar: ToolbarContent {
    let model: DesktopSessionModel
    let compact: Bool

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            soundButton
        }
    }

    /// Muted shows the slashed speaker in `label`; on shows the waves in the accent tint (UI-SPEC Color accent 4).
    static func soundGlyph(on: Bool) -> (symbol: String, label: String) {
        on ? ("speaker.wave.2.fill", "Mute") : ("speaker.slash.fill", "Unmute")
    }

    private var soundButton: some View {
        let glyph = Self.soundGlyph(on: model.soundOn)
        return Button(glyph.label, systemImage: glyph.symbol) { model.toggleSound() }
            .foregroundStyle(model.soundOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .help(glyph.label)
            .accessibilityIdentifier("desktop.sound")
    }
}
