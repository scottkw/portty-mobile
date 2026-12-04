import Observation
import SwiftTerm
import SwiftUI
import UIKit

/// Find in the scrollback and screen over SwiftTerm's search (TERM-08). Lives while the find bar is open: it turns
/// on the match highlights when made and puts the normal selection colour back on `close()`.
@MainActor @Observable
final class FindController {
    static let limit = 1000
    private static let options = SearchOptions(caseSensitive: false)

    @ObservationIgnored let terminalView: TerminalView
    @ObservationIgnored private let selectionColor: UIColor

    var query = "" {
        didSet { if query != oldValue { restart() } }
    }
    private(set) var index = 0
    private(set) var total = 0

    init(terminalView: TerminalView) {
        self.terminalView = terminalView
        selectionColor = terminalView.selectedTextBackgroundColor
        // All matches yellow; the current match is SwiftTerm's selection, shown orange. SwiftTerm draws no ring.
        terminalView.highlightsAllSearchMatches = true
        terminalView.searchMatchBackgroundColor = UIColor.systemYellow.withAlphaComponent(0.4)
        terminalView.searchMatchForegroundColor = nil
        terminalView.selectedTextBackgroundColor = UIColor.systemOrange.withAlphaComponent(0.7)
    }

    /// "n of m", "n of 999+" past the limit, "No matches", or nothing for an empty query.
    var countText: String? {
        guard !query.isEmpty else { return nil }
        guard total > 0 else { return "No matches" }
        return "\(index) of \(total >= Self.limit ? "999+" : String(total))"
    }

    var canStep: Bool { !query.isEmpty && total > 0 }

    func next() { step(forward: true) }
    func previous() { step(forward: false) }

    func close() {
        terminalView.clearSearch()
        terminalView.highlightsAllSearchMatches = false
        terminalView.selectedTextBackgroundColor = selectionColor
    }

    /// A new query starts from scratch so the first match is the first one found, not one after the old selection.
    private func restart() {
        terminalView.clearSearch()
        guard !query.isEmpty else {
            (index, total) = (0, 0)
            return
        }
        step(forward: true)
    }

    private func step(forward: Bool) {
        guard !query.isEmpty else { return }
        if forward {
            terminalView.findNext(query, options: Self.options)
        } else {
            terminalView.findPrevious(query, options: Self.options)
        }
        // shortcut: counts on the main actor; move off it if a huge scrollback makes typing lag (UI-SPEC backstop).
        (index, total) = terminalView.searchMatchSummary(query, options: Self.options, limit: Self.limit)
    }
}

/// 52 pt bar docked above the key bar or keyboard: query field, count, previous, next and Close Find.
struct FindBar: View {
    @Bindable var find: FindController
    /// Cmd+F while the bar is open puts the cursor back in the field.
    let focusRequest: Int
    let background: SwiftUI.Color
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("Find in scrollback", text: $find.query)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit {
                    find.next()
                    focused = true
                }
                // Hardware keyboard (UI-SPEC): Return next match, Shift+Return previous, Esc closes find.
                .onKeyPress(keys: [.return, .escape]) { press in
                    if press.key == .escape {
                        close()
                    } else if press.modifiers.contains(.shift) {
                        find.previous()
                    } else {
                        find.next()
                    }
                    return .handled
                }
            if let count = find.countText {
                Text(count)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("find.count")
            }
            barButton("chevron.up", "Previous Match", action: find.previous).disabled(!find.canStep)
            barButton("chevron.down", "Next Match", action: find.next).disabled(!find.canStep)
            barButton("xmark", "Close Find", action: close)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(height: 52)
        .background(background)
        .onAppear { focused = true }
        .onChange(of: focusRequest) { focused = true }
    }

    private func barButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
        .help(label)
    }
}
