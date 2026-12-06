#if GUEST_LINKS
import PorttyKit
import SwiftUI

/// Guest links the user opened, the last section of the host list (UI-SPEC "Recent guest links"; CONTEXT D-18, D-19).
/// Quieter than own Macs: secondary icon, no status label. A link is not a SurfaceRef, so rows are plain Buttons (no
/// selection, no Cmd+number, no new window). Rows show only the Mac name and the opened date, never the token.
struct SharedWithYouSection: View {
    let guestLinks: GuestLinks
    @Environment(WorkspaceModel.self) private var workspace

    var body: some View {
        Section {
            ForEach(guestLinks.recents) { record in
                Button { open(record) } label: { row(record, now: Date()) }
                    .tint(.primary)
                    .accessibilityLabel(Self.accessibilityLabel(for: record, now: Date(), calendar: .current))
                    .swipeActions {
                        Button("Delete", role: .destructive) { delete(record) }
                    }
                    .contextMenu {
                        Button("Delete Link", systemImage: "trash", role: .destructive) { delete(record) }
                    }
            }
        } header: {
            Text("Shared with You").textCase(nil)
        }
    }

    private func row(_ record: GuestLinkRecord, now: Date) -> some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.link.displayName)
                    Text(Self.openedLine(for: record.openedAt, now: now, calendar: .current))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "link").foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func open(_ record: GuestLinkRecord) {
        do {
            try guestLinks.connect(record.link, in: workspace)
        } catch {
            workspace.showToast("Couldn't save this on your device. Try again.", for: .seconds(4))
        }
    }

    private func delete(_ record: GuestLinkRecord) {
        do {
            try guestLinks.delete(id: record.id)
        } catch {
            workspace.showToast("Couldn't remove this from your device. Try again.", for: .seconds(4))
        }
    }

    /// "today", "yesterday", "3 Dec", or "3 Dec 2025" in another year.
    nonisolated static func openedDate(for date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday"
        }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.dateFormat = sameYear ? "d MMM" : "d MMM yyyy"
        return formatter.string(from: date)
    }

    nonisolated static func openedLine(for date: Date, now: Date, calendar: Calendar) -> String {
        "Opened \(openedDate(for: date, now: now, calendar: calendar))"
    }

    nonisolated static func accessibilityLabel(for record: GuestLinkRecord, now: Date, calendar: Calendar) -> String {
        "\(record.link.displayName), guest link, opened \(openedDate(for: record.openedAt, now: now, calendar: calendar))"
    }
}
#endif
