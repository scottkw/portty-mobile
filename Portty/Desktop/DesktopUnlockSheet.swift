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

    static let help = "Portty never saves it. Wrong tries count toward the Mac's own limit."

    private var busy: Bool { model.unlockSentAt != nil || model.unlockStatus?.state == .unlocking }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Mac password", text: $password)
                        .focused($focused)
                        .submitLabel(.go)
                        .onSubmit(submit)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("desktop.unlock.password")
                } footer: {
                    Text(Self.help).font(.footnote)
                }
                Section {
                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if busy { ProgressView() }
                            Text(busy ? "Unlocking..." : "Unlock")
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(password.isEmpty || busy)
                    .accessibilityIdentifier("desktop.unlock.submit")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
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
    }

    private func submit() {
        guard !password.isEmpty, !busy else { return }
        model.sendUnlock(password)
        password = ""
    }
}
