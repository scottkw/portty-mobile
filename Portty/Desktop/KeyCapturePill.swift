import SwiftUI

/// The Keyboard captured pill (UI-SPEC Desktop key capture, U-04): always visible while capture is on, first in the
/// desktop's top overlay stack; a tap releases the keyboard. A labelled control at least 44 pt high.
struct KeyCapturePill: View {
    let model: DesktopSessionModel

    static let title = "Keyboard captured"
    static let detail = "Release with Control-Option-Command-Return (⌃⌥⌘↩), or tap here."

    var body: some View {
        Button { model.releaseCapture(reason: .menu) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "keyboard.fill").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 0) {
                    Text(Self.title).font(.footnote.weight(.semibold))
                    Text(Self.detail).font(.footnote)
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.title)
        .accessibilityHint("Double-tap to release the keyboard. You can also press Control, Option, Command and Return together.")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("capture.pill")
    }
}
