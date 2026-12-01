import Foundation
import Observation
import PorttyKit
import SwiftTerm
import UIKit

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
    /// Plan 02-07 supplies the Mac's font and the device setting; plan 02-09 wires them.
    private(set) var fontSize = FitMaths.defaultFontSize
    /// "{n} pt" while pinching, then "{cols} × {rows}" for a second after the claim is sent.
    private(set) var pinchHUD: String?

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
        container.onPinchProgress = { [weak self] size in self?.pinchHUD = size.map { "\($0) pt" } }
        container.onPinchEnded = { [weak self] size in self?.pinchEnded(fontSize: size) }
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
                container.outputDidArrive()
            case .meta, .title, .pong, .preview, .unknown:
                break
            }
        }
    }

    /// A pinch ended at `fontSize`: commit the font, keep the emulator at the Mac's grid, then claim the grid once with
    /// the fit for this screen. The new grid is applied only when the Mac echoes it as a grid frame.
    func pinchEnded(fontSize: Int) {
        self.fontSize = fontSize
        terminalView.font = UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        // Setting the font re-fits the emulator to the old frame; put it back at the host grid at the new cell size.
        if let hostGrid { container.applyHostGrid(hostGrid) }
        let viewport = container.viewportSize
        let fit = FitMaths.fit(viewportWidth: viewport.width, viewportHeight: viewport.height, cell: container.cellSize)
        guard claim(fit) else {
            pinchHUD = nil
            return
        }
        let hud = "\(fit.cols) × \(fit.rows)"
        pinchHUD = hud
        Task {
            try? await Task.sleep(for: .seconds(1))
            if pinchHUD == hud { pinchHUD = nil }
        }
    }

    /// The only place a resize frame is sent. Returns whether it was sent (only while live).
    @discardableResult
    func claim(_ grid: GridSize) -> Bool {
        guard status == .live else { return false }
        input.continuation.yield(ClientFrame.claimResize(cols: UInt16(grid.cols), rows: UInt16(grid.rows)))
        return true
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
        container.resumeAutoFollow()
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
