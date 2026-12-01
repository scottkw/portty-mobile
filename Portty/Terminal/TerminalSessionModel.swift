import Foundation
import Observation
import PorttyKit
import SwiftTerm

/// One live terminal session: mints a capability, opens the stream, feeds SwiftTerm and sends what the user types.
/// A pure grid follower: the Mac owns the grid and this viewer only ever claims it on an explicit user action.
@MainActor @Observable
final class TerminalSessionModel: TerminalViewDelegate {
    enum Status: Equatable {
        case connecting
        case live
        case closed(String)
    }

    private(set) var status = Status.connecting
    private(set) var hostGrid: GridSize?

    let route: SessionRoute

    @ObservationIgnored let terminalView = TerminalView(frame: .zero)
    @ObservationIgnored let container: GridScrollContainer
    @ObservationIgnored private let backend: any MacBackend
    @ObservationIgnored private var tracker = ResumeTracker()
    @ObservationIgnored private var rendered = false
    @ObservationIgnored private var connection: (any WireConnection)?
    @ObservationIgnored private let input = AsyncStream<Data>.makeStream()

    init(route: SessionRoute, backend: any MacBackend) {
        self.route = route
        self.backend = backend
        container = GridScrollContainer(terminalView: terminalView)
        terminalView.terminalDelegate = self
    }

    func run() async {
        do {
            // A fresh capability on every connect. It stays a local: never stored, logged or put in status text.
            let cap = try await backend.mintSessionCap(sessionID: route.sessionID)
            let connection = try await backend.openTerminal(sessionID: route.sessionID, cap: cap, resume: nil)
            self.connection = connection
            // One sender keeps typed frames in order.
            let frames = input.stream
            let sender = Task {
                for await frame in frames {
                    do { try await connection.send(.binary(frame)) } catch { return }
                }
            }
            defer { sender.cancel() }
            for try await event in connection.events { handle(event) }
            if case .closed = status {} else { status = .closed("Ended") }
        } catch {
            status = .closed(Self.describe(error))
        }
    }

    func stop() async {
        input.continuation.finish()
        await connection?.close()
    }

    private func handle(_ event: WireEvent) {
        switch event {
        case .closed(_, let reason):
            status = .closed(reason.isEmpty ? "Ended" : String(reason.prefix(40)))
        case .message(.text):
            status = .closed("Unexpected message")
        case .message(.binary(let data)):
            let frame: ServerFrame
            do {
                frame = try ServerFrame.decode(data)
            } catch {
                tracker.invalidate()
                return
            }
            let effect = tracker.apply(frame, hasRendered: rendered)
            if effect == .resetEmulator { terminalView.resetToInitialState() }
            if effect == .replayComplete { status = .live }
            switch frame {
            case .grid(let cols, let rows):
                // Bounded to 1...1000 per axis by ServerFrame.decode.
                let grid = GridSize(cols: Int(cols), rows: Int(rows))
                hostGrid = grid
                container.applyHostGrid(grid)
            case .output(let payload):
                terminalView.feed(byteArray: ArraySlice(payload))
                rendered = true
            case .meta, .title, .pong, .preview, .unknown:
                break
            }
        }
    }

    /// Short and URL-free: a Mac's error text may carry the address, which carries a capability.
    private static func describe(_ error: any Error) -> String {
        switch error as? MacBackendError {
        case .notShared?: "Not shared"
        case .otherAccount?: "Different account"
        case .handshakeRefused?, .unreachable?: "Can't reach"
        default: "Connection failed"
        }
    }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        for frame in ClientFrame.input(Data(data)) { input.continuation.yield(frame) }
    }

    /// Sends nothing: this viewer follows the host grid and never reports its own size.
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
