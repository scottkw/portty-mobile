import PorttyKit
import SwiftUI

/// The desktop screen's trailing toolbar (UI-SPEC Desktop screen layout, CONTEXT D-12): native owns the chrome and the
/// page only carries out its commands.
/// - Compact (iPhone): Sound, Keyboard toggle, Desktop Options (with Show... inside).
/// - Compact (iPhone) also puts Send Keys and Clipboard... inside Desktop Options.
/// - Regular (iPad): Show, Send Keys, Clipboard, Sound, Keyboard toggle, Desktop Options.
struct DesktopToolbar: ToolbarContent {
    let model: DesktopSessionModel
    let compact: Bool
    /// Laptop mode: the key row's pinned key is the only keyboard control (plan 06-07, D-14).
    var laptop = false
    /// The Show list is open (a popover on iPad, a sheet on iPhone).
    @Binding var showingSurfaces: Bool
    /// The Clipboard popover is open (a popover at every width).
    @Binding var showingClipboard: Bool

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !compact, !picker.hidden { showButton }
            if !compact, model.sendKeys != nil { sendKeysMenu }
            if !compact, !clipboard.hidden { clipboardButton }
            soundButton
            // View Only hides the keyboard toggle (CONTEXT D-20); laptop mode moves it to the key row.
            if LaptopDesktopChrome.showsToolbarKeyboardToggle(laptop: laptop, viewOnly: model.mode != .control) {
                keyboardButton
            }
            optionsMenu
        }
    }

    /// Muted shows the slashed speaker in `label`; on shows the waves in the accent tint (UI-SPEC Color accent 4).
    static func soundGlyph(on: Bool) -> (symbol: String, label: String) {
        on ? ("speaker.wave.2.fill", "Mute") : ("speaker.slash.fill", "Unmute")
    }

    /// Fit to Screen's subtitle: the current zoom, with a decimal only when it has one ("Zoom 1×", "Zoom 2.5×").
    static func fitSubtitle(_ scale: Double) -> String {
        "Zoom \(scale.formatted(.number.precision(.fractionLength(0...1))))×"
    }

    /// Why Control can't be chosen now, shown as its subtitle; nil when it can.
    static func controlReason(_ model: DesktopSessionModel) -> String? {
        if let rights = model.rights, !rights.control { return "This Mac allows viewing only" }
        return model.availability(.control).reason
    }

    private var picker: DesktopItemAvailability { model.availability(.picker) }
    private var clipboard: DesktopItemAvailability { model.availability(.clipboard) }

    private var soundButton: some View {
        let glyph = Self.soundGlyph(on: model.soundOn)
        return Button(glyph.label, systemImage: glyph.symbol) { model.toggleSound() }
            .foregroundStyle(model.soundOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .help(glyph.label)
            .accessibilityIdentifier("desktop.sound")
    }

    /// Show Keyboard / Hide Keyboard (UI-SPEC Keyboard and key row).
    static func keyboardGlyph(up: Bool) -> (symbol: String, label: String) {
        up ? ("keyboard.chevron.compact.down", "Hide Keyboard") : ("keyboard", "Show Keyboard")
    }

    private var keyboardButton: some View {
        let glyph = Self.keyboardGlyph(up: model.keyboardUp)
        return Button(glyph.label, systemImage: glyph.symbol) { model.setKeyboard(!model.keyboardUp) }
            .help(glyph.label)
            .accessibilityIdentifier("desktop.keyboard")
    }

    private var optionsMenu: some View {
        Menu {
            // A guest sees Mode and Touch only while the Mac grants control (UI-SPEC rights-gated chrome).
            if !model.isGuest || model.rights?.control == true {
                Section("Mode") {
                    Toggle("View Only", isOn: modeBinding(.view))
                    Toggle(isOn: modeBinding(.control)) {
                        Text("Control")
                        if let reason = Self.controlReason(model) { Text(reason) }
                    }
                    .disabled(model.rights?.control != true || Self.controlReason(model) != nil)
                }
                // Toggles as in Mode: an inline Picker in a Menu renders no "Touch" header, even inside a Section.
                // Laptop mode's pad is always a trackpad: hidden there, the stored choice untouched (D-14).
                if LaptopDesktopChrome.showsTouchSection(laptop: laptop) {
                    Section("Touch") {
                        Toggle("Trackpad", isOn: touchBinding(.trackpad))
                        Toggle("Direct Touch", isOn: touchBinding(.direct))
                    }
                }
            }
            // iPad only, Control only (UI-SPEC U-05); choosing it again (or the pill, or the chord) releases.
            if model.isPad, model.mode == .control {
                Section("Keyboard") {
                    Toggle(isOn: captureBinding) {
                        Text("Capture Keyboard")
                        Text("Release with Control-Option-Command-Return")
                    }
                    .disabled(!model.canSendKeys)
                    // UI-SPEC id; SwiftUI drops it inside a Menu, so UI rows find the item by its label.
                    .accessibilityIdentifier("capture.toggle")
                }
            }
            if compact, !picker.hidden {
                Button { showingSurfaces = true } label: {
                    Label("Show...", systemImage: "display")
                    Text(model.showLabel)
                }
                .disabled(picker.disabled)
            }
            if compact, model.sendKeys != nil {
                Menu { DesktopSendKeysItems(model: model) } label: { Label("Send Keys", systemImage: "command") }
            }
            if compact, !clipboard.hidden {
                Button("Clipboard...", systemImage: "doc.on.clipboard") { showingClipboard = true }
                    .disabled(clipboard.disabled)
            }
            Button { model.fitToScreen() } label: {
                Label("Fit to Screen", systemImage: "arrow.down.right.and.arrow.up.left")
                Text(Self.fitSubtitle(model.zoomScale))
            }
        } label: {
            Label("Desktop Options", systemImage: "ellipsis.circle")
        }
        .help("Desktop Options")
        .accessibilityIdentifier("desktop.options")
        // A Menu has no on-open hook (its content appears when the toolbar is built), so the list is a view of its own
        // that asks for the Mac's surfaces each time it opens. Compact width shows the popover as a sheet.
        .popover(isPresented: compact ? $showingSurfaces : .constant(false)) { DesktopSurfacePicker(model: model) }
        .popover(isPresented: compact ? $showingClipboard : .constant(false)) { DesktopClipboardPopover(model: model) }
    }

    /// The iPad's own Send Keys item (UI-SPEC U-02).
    private var sendKeysMenu: some View {
        Menu { DesktopSendKeysItems(model: model) } label: { Label("Send Keys", systemImage: "command") }
            .help("Send Keys")
            .accessibilityIdentifier("desktop.sendKeys")
    }

    /// The iPad's own Clipboard item (UI-SPEC U-02); the popover hangs from it.
    private var clipboardButton: some View {
        Button("Clipboard", systemImage: "doc.on.clipboard") { showingClipboard = true }
            .disabled(clipboard.disabled)
            .help("Clipboard")
            .accessibilityIdentifier("desktop.clipboard")
            .popover(isPresented: compact ? .constant(false) : $showingClipboard) { DesktopClipboardPopover(model: model) }
    }

    /// The iPad's own Show item: the surface name, middle-truncated on one line.
    private var showButton: some View {
        Button { showingSurfaces = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "display")
                Text(model.showLabel).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220)
            }
        }
        .disabled(picker.disabled)
        .help("Show Display or Window")
        .accessibilityLabel("Show Display or Window")
        .accessibilityValue(model.showLabel)
        .accessibilityIdentifier("desktop.show")
        .popover(isPresented: compact ? .constant(false) : $showingSurfaces) { DesktopSurfacePicker(model: model) }
    }

    private func modeBinding(_ mode: DesktopControlMode) -> Binding<Bool> {
        Binding(get: { model.mode == mode }, set: { if $0 { model.setMode(mode) } })
    }

    private var captureBinding: Binding<Bool> {
        Binding(get: { model.captureKeyboard }, set: { $0 ? model.startCapture() : model.releaseCapture(reason: .menu) })
    }

    private func touchBinding(_ mode: DesktopTouchMode) -> Binding<Bool> {
        Binding(get: { model.touchMode == mode }, set: { if $0 { model.setTouchMode(mode) } })
    }
}

/// The Send Keys items, for the iPad toolbar menu and the iPhone Desktop Options submenu (the key row builds the same
/// items in UIKit, DesktopKeyRow.sendKeysMenu). Lock Screen... only opens the Lock This Mac alert.
struct DesktopSendKeysItems: View {
    let model: DesktopSessionModel

    var body: some View {
        let state = model.sendKeys
        Group {
            ForEach(SendKeysChord.allCases.filter { $0 != .lockScreen }, id: \.self) { item($0) }
            // Never for a guest: no divider, no Lock Screen....
            if model.offersLockScreen {
                Divider()
                item(.lockScreen)
            }
        }
        .disabled(state?.enabled != true)
        if let caption = state?.caption { Text(caption) }
    }

    /// An item this Mac turned off is disabled, with the caption as its second line.
    private func item(_ chord: SendKeysChord) -> some View {
        let off = model.isOff(chord)
        return Button { model.sendKeys(chord) } label: {
            Text(chord.title)
            if let subtitle = off ? SendKeysChord.offCaption : chord.subtitle { Text(subtitle) }
        }
        .disabled(off)
    }
}

/// Displays and windows, asked for each time the list opens (UI-SPEC Display or window picker). The current surface has
/// a checkmark; a pick keeps the current picture until the Mac confirms it. A long list scrolls; long names truncate.
struct DesktopSurfacePicker: View {
    let model: DesktopSessionModel
    @Environment(\.dismiss) private var dismiss

    static let windowCaption = "Menus and pop-ups don't appear in a window share. Show a display to see them."

    var body: some View {
        NavigationStack {
            List {
                Section("Displays") {
                    switch model.surfaceList {
                    case .loading:
                        Text("Loading...").foregroundStyle(.secondary)
                    case .failed:
                        Text("Couldn't load the list. Close the menu and try again.").foregroundStyle(.secondary)
                    case .ready(let list):
                        ForEach(list.displays) { row(.display, $0) }
                    }
                }
                if case .ready(let list) = model.surfaceList {
                    Section {
                        if list.windows.isEmpty { Text("No windows to show").foregroundStyle(.secondary) }
                        ForEach(list.windows) { row(.window, $0) }
                    } header: {
                        Text("Windows")
                    } footer: {
                        if model.surface?.kind == .window { Text(Self.windowCaption) }
                    }
                }
            }
            .navigationTitle("Show")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 360, idealHeight: 480)
        .presentationDetents([.medium, .large])
        .onAppear { model.requestSurfaces() }
    }

    private func row(_ kind: DesktopSurfaceKind, _ entry: DesktopSurfaceList.Entry) -> some View {
        let name = entry.name.isEmpty ? (kind == .display ? "Display" : "Window") : entry.name
        let current = model.surface?.kind == kind && model.surface?.id == entry.id
        return Button {
            model.select(kind, id: entry.id, name: name)
            dismiss()
        } label: {
            HStack {
                Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(.primary)
                Spacer()
                if current { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
        .accessibilityAddTraits(current ? .isSelected : [])
        // UI rows pick by kind without reading (or printing) the Mac's surface names.
        .accessibilityIdentifier("desktop.surface.\(kind.rawValue)")
    }
}
