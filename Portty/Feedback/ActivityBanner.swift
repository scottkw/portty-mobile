import PorttyKit
import SwiftUI

/// The activity banner slot (UI-SPEC "Activity banner"): shows `ActivityCenter`'s current banner, if any. Program
/// text is plain `Text` only, never a link or an action (T-04-07).
struct ActivityBanner: View {
    var center = ActivityCenter.shared
    @Environment(WorkspaceModel.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        ZStack {
            if let content = center.current {
                banner(content)
                    .id(content.id)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: center.current?.id)
    }

    private func banner(_ content: ActivityBannerContent) -> some View {
        let look = content.kind.look
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: look.symbol)
                .foregroundStyle(look.role.color)
                .padding(.top, 2)
                .accessibilityHidden(true)
            // One line in compact height (iPhone landscape): two lines at large text ran under the soft keyboard (04-13).
            let text = verticalSizeClass == .compact
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            text {
                Text(content.sessionName).font(.headline).lineLimit(1).truncationMode(.tail)
                Text(look.detail).font(.body).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { center.activate(content, in: workspace) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { center.activate(content, in: workspace) }
            Button { center.dismiss(id: content.id) } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .padding(.leading, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: 400)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
        .gesture(DragGesture(minimumDistance: 10).onEnded { drag in
            if drag.translation.height < -20 { center.dismiss(id: content.id) }
        })
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("banner.activity")
        .task(id: content.id) {
            AccessibilityNotification.Announcement("\(content.sessionName): \(look.detail)").post()
        }
    }
}

extension ActivityKind {
    /// Icon, status role and detail line per the UI-SPEC table.
    var look: (symbol: String, role: TerminalPresentation.StatusRole, detail: String) {
        switch self {
        case .bell: ("bell.fill", .neutral, "Bell")
        case .message(let text): ("text.bubble.fill", .neutral, text)
        case .progressStarted: ("hourglass", .neutral, "Progress started")
        case .progressComplete: ("checkmark.circle.fill", .good, "Progress complete")
        case .progressError(let percent): ("exclamationmark.triangle.fill", .attention, "Progress hit an error" + Self.at(percent))
        case .progressPaused(let percent): ("pause.circle.fill", .attention, "Progress paused" + Self.at(percent))
        }
    }

    private static func at(_ percent: Int?) -> String {
        percent.map { " at \($0)%" } ?? ""
    }
}
