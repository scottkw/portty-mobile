import PorttyKit
import SwiftUI

/// Unlock This Mac (UI-SPEC Lock card and Unlock This Mac sheet, CONTEXT D-21). The password lives only in this view's
/// own state: it is sent once through `sendUnlock` and emptied in the same step, and emptied again on Don't Unlock, on
/// any dismissal and whenever the scene leaves active. The field sets no content type, so iOS offers neither AutoFill nor
/// Save Password (RESEARCH Pitfall 10).
struct DesktopUnlockSheet: View {
    let model: DesktopSessionModel
    @State private var password = ""
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            // Ticks once a second, so a rate-limit or pause countdown and the 8 s no-answer wait show without a timer.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                form(model.unlockLine(at: .now))
            }
            .navigationTitle("Unlock This Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Don't Unlock") {
                        password = ""
                        model.showingUnlock = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
        .onAppear { focused = true }
        .onDisappear { password = "" }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { password = "" }
        }
        // A wrong password puts the user back in the field, the one place focus moves for them (the Mac panel).
        .onChange(of: model.unlockStatusAt) {
            if model.unlockStatus?.state == .failed { focused = true }
        }
    }

    private func form(_ line: UnlockLine) -> some View {
        let busy = line.kind == .unlocking || line.kind == .retrying
        return Form {
            Section {
                SecureField("Mac password", text: $password)
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit { submit(line) }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("desktop.unlock.password")
            } footer: {
                UnlockLineView(line: line)
            }
            Section {
                Button { submit(line) } label: {
                    HStack(spacing: 8) {
                        if busy { ProgressView() }
                        Text(busy ? "Unlocking..." : "Unlock")
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(password.isEmpty || line.blocksUnlock)
                .accessibilityIdentifier("desktop.unlock.submit")
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        // VoiceOver hears each new line once: a new Mac answer or a local change, never a countdown tick.
        .onChange(of: [line.announcement, String(describing: model.unlockStatusAt)]) {
            guard line.kind != .help else { return }
            var announcement = AttributedString(line.announcement)
            if line.isAlert { announcement.accessibilitySpeechAnnouncementPriority = .high }
            AccessibilityNotification.Announcement(announcement).post()
        }
    }

    private func submit(_ line: UnlockLine) {
        guard !password.isEmpty, !line.blocksUnlock else { return }
        // A refused send keeps what was typed (WR-06); the line already says why the button is off.
        if model.sendUnlock(password) { password = "" }
    }
}

/// One status line under the field (two for the pause warning or a countdown under a wrong try); wraps at any size.
private struct UnlockLineView: View {
    let line: UnlockLine

    private var icon: (name: String, role: DesktopPresentation.StatusRole)? {
        switch line.kind {
        case .help, .reconnecting: nil
        case .unlocking, .retrying: ("clock", .neutral)
        case .rateLimited: line.detail == nil ? ("clock", .neutral) : ("exclamationmark.triangle.fill", .attention)
        case .accessibility, .couldNotRun, .wrong, .paused, .capsLock, .unmappable: ("exclamationmark.triangle.fill", .attention)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let icon {
                    Image(systemName: icon.name).foregroundStyle(icon.role.color).accessibilityHidden(true)
                }
                Text(line.text)
            }
            if let detail = line.detail { Text(detail) }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("desktop.unlock.status")
    }
}
