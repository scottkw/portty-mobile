#if DIAGNOSTICS
import Observation
import PorttyKit
import SwiftTerm
import SwiftUI
import UIKit

/// Keeps the terminal at exactly the host's grid. The terminal view recomputes its own grid from its frame, so
/// the frame is set to the host grid's pixel size (plus 1 pt so rounding never loses a column). A grid larger
/// than the sheet is clipped: shortcut, the spike only needs to see the stream render and echo.
final class GridHostView: UIView {
    let terminal: TerminalView

    init(terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(terminal)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func applyHostGrid() {
        let size = terminal.getOptimalFrameSize().size
        terminal.frame = CGRect(x: 0, y: 0, width: size.width + 1, height: size.height + 1)
    }
}

/// S4: one live connection to the throwaway session, shown by SwiftTerm. Follows the host grid and never claims it:
/// the only frames sent are ClientFrame.input for what the user types.
@MainActor @Observable
final class TerminalSpikeSession: TerminalViewDelegate {
    var status = "connecting"

    @ObservationIgnored let host: GridHostView
    @ObservationIgnored private let view = TerminalView(frame: .zero)
    @ObservationIgnored private var tracker = ResumeTracker()
    @ObservationIgnored private var rendered = false
    @ObservationIgnored private var connection: (any WireConnection)?
    @ObservationIgnored private let input = AsyncStream<Data>.makeStream()

    init() {
        host = GridHostView(terminal: view)
        view.terminalDelegate = self
    }

    func run(_ model: DiagnosticsModel) async {
        do {
            let connection = try await model.openSpikeTerminal()
            self.connection = connection
            status = "joining"
            // One sender keeps typed frames in order.
            let frames = input.stream
            let sender = Task {
                for await frame in frames {
                    do { try await connection.send(.binary(frame)) } catch { return }
                }
            }
            defer { sender.cancel() }
            for try await event in connection.events { handle(event) }
            status = "stream ended"
        } catch {
            status = "failed: \(error)"
        }
    }

    func stop() async {
        input.continuation.finish()
        await connection?.close()
    }

    private func handle(_ event: WireEvent) {
        switch event {
        case .closed(let code, let reason):
            status = "closed code=\(code) reason=\(reason.prefix(40))"
        case .message(.text):
            status = "unexpected text frame"
        case .message(.binary(let data)):
            let frame: ServerFrame
            do {
                frame = try ServerFrame.decode(data)
            } catch {
                tracker.invalidate()
                status = "bad frame: \(error)"
                return
            }
            if tracker.apply(frame, hasRendered: rendered) == .resetEmulator { view.resetToInitialState() }
            switch frame {
            case .grid(let cols, let rows):
                view.resize(cols: Int(cols), rows: Int(rows))
                host.applyHostGrid()
                status = "live, host grid \(cols)x\(rows)"
            case .output(let payload):
                view.feed(byteArray: ArraySlice(payload))
                rendered = true
            case .meta, .title, .pong, .preview, .unknown:
                break
            }
        }
    }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        for frame in ClientFrame.input(Data(data)) { input.continuation.yield(frame) }
    }

    /// Sends nothing: this viewer follows the host's grid and never reports or claims its own size.
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

private struct TerminalHost: UIViewRepresentable {
    let host: GridHostView

    func makeUIView(context: Context) -> GridHostView {
        let terminal = host.terminal
        DispatchQueue.main.async { _ = terminal.becomeFirstResponder() }
        return host
    }

    func updateUIView(_ host: GridHostView, context: Context) {}
}

struct TerminalSpikeView: View {
    let model: DiagnosticsModel
    @State private var session = TerminalSpikeSession()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                TerminalHost(host: session.host)
                Text(session.status).font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Text("Echo seen after typing a key?")
                    Spacer()
                    Button("Yes") { model.setHuman(.S4, "Yes") }
                    Button("No") { model.setHuman(.S4, "No") }
                }
                .padding(.horizontal)
            }
            .navigationTitle("S4 SwiftTerm live view")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
            // Cancelled when the sheet goes away, which cancels the connection's stream.
            .task { await session.run(model) }
        }
        .onDisappear { Task { await session.stop() } }
    }
}
#endif
