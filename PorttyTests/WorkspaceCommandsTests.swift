import Foundation
import PorttyKit
import Testing
@testable import Portty

/// Plan 04-05: the Cmd menu commands (IPAD-03, CONTEXT D-12). Go items follow the sidebar order from SidebarOrder,
/// Previous and Next wrap, and the font shortcuts never claim the Mac's grid (TERM-05).
@MainActor
@Suite("WorkspaceCommandsTests", .serialized)
struct WorkspaceCommandsTests {
    private static let host = try! MacHost("mac.example.invalid")

    private static func entry(
        _ fqdn: String, _ phase: HostEntry.Phase, sessions: [String], desktop: Bool
    ) -> HostEntry {
        HostEntry(host: try! MacHost(fqdn), source: .typed, phase: phase,
                  sessions: sessions.map { CachedSession(id: $0, name: "name-\($0)") }, desktopAlways: desktop,
                  seenPortty: true)
    }

    /// A Mac with the Desktop row and sessions `ids`; every session goes Live at 80x24 and answers frames with pongs.
    private static func directory(_ recorder: SentRecorder, ids: [String] = ["a", "b"]) -> HostDirectory {
        let script = MacScript(
            probe: MacProbe(sessions: ids.map {
                SessionMeta(id: $0, name: "name-\($0)", status: "running", url: "https://mac.example.invalid:7444/sessions/\($0)")
            }, desktopAlways: true),
            sessionCaps: Dictionary(uniqueKeysWithValues: ids.map { ($0, "CAP-\($0)") }),
            desktopCap: nil,
            terminal: [
                .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
                .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
                .server(.binary(Data([0x01]) + Data("mac$ ".utf8))),
                .server(.binary(Data([0x20]) + Data(#"{"offset":5}"#.utf8))),
            ] + (0..<200).flatMap { _ in [ScriptStep.expectClient("any", { _ in true }), .server(.binary(Data([0x04])))] },
            desktop: []
        )
        return HostDirectory { _ in RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder) }
    }

    private func wait(_ timeout: Duration = .seconds(30), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func readyWorkspace(_ recorder: SentRecorder) async throws -> WorkspaceModel {
        let directory = Self.directory(recorder)
        try directory.addTyped(Self.host.fqdn)
        #expect(await wait { directory.entries.first?.state == .ready && directory.entries.first?.isChecking == false })
        return WorkspaceModel(directory: directory)
    }

    private static let desktop = SurfaceRef(host: host, kind: .desktop)
    private static func session(_ id: String) -> SurfaceRef { SurfaceRef(host: host, kind: .session(id: id)) }

    // MARK: SidebarOrder

    @Test func sidebarOrderIsDesktopThenSessionsPerMac() {
        let a = Self.entry("a.example.invalid", .resolved(.ready), sessions: ["s1", "s2"], desktop: true)
        let b = Self.entry("b.example.invalid", .resolved(.ready), sessions: ["t1"], desktop: false)
        let items = SidebarOrder.items(entries: [a, b])
        #expect(items.map(\.surface) == [
            SurfaceRef(host: a.host, kind: .desktop),
            SurfaceRef(host: a.host, kind: .session(id: "s1")),
            SurfaceRef(host: a.host, kind: .session(id: "s2")),
            SurfaceRef(host: b.host, kind: .session(id: "t1")),
        ])
        #expect(items.map(\.goTitle) == ["Desktop on a", "name-s1 on a", "name-s2 on a", "name-t1 on b"])
    }

    @Test func checkingMacShowsLastSessionsWithoutDesktop() {
        let checking = Self.entry("c.example.invalid", .checking(lastKnown: .ready), sessions: ["x"], desktop: true)
        #expect(SidebarOrder.items(for: checking).map(\.surface) == [SurfaceRef(host: checking.host, kind: .session(id: "x"))])
    }

    @Test func nonReadyMacContributesNothing() {
        let down = Self.entry("d.example.invalid", .resolved(.unreachable), sessions: ["x"], desktop: true)
        #expect(SidebarOrder.items(for: down).isEmpty)
    }

    @Test func neighbourWrapsAndHandlesEmpty() {
        let items = SidebarOrder.items(entries: [
            Self.entry("a.example.invalid", .resolved(.ready), sessions: ["x", "y", "z"], desktop: false)])
        let refs = items.map(\.surface)
        #expect(SidebarOrder.neighbour(of: refs[2], in: items, forward: true) == refs[0])
        #expect(SidebarOrder.neighbour(of: refs[0], in: items, forward: false) == refs[2])
        #expect(SidebarOrder.neighbour(of: refs[0], in: items, forward: true) == refs[1])
        #expect(SidebarOrder.neighbour(of: nil, in: items, forward: true) == refs[0])
        #expect(SidebarOrder.neighbour(of: nil, in: [], forward: true) == nil)
        #expect(SidebarOrder.neighbour(of: refs[0], in: [], forward: false) == nil)
        #expect(SidebarOrder.neighbour(of: refs[0], in: [items[0]], forward: true) == refs[0])
    }

    // MARK: WorkspaceModel

    @Test func goItemTitlesFollowTheSidebar() async throws {
        let workspace = try await readyWorkspace(SentRecorder())
        #expect(workspace.goItemTitle(1) == "Desktop on mac")
        #expect(workspace.goItemTitle(2) == "name-a on mac")
        #expect(workspace.goItemTitle(3) == "name-b on mac")
        #expect(workspace.goItemTitle(4) == "Item 4")
        #expect(workspace.sidebarItems.count == 3)
    }

    @Test func openAndStepThroughTheSidebar() async throws {
        let workspace = try await readyWorkspace(SentRecorder())
        workspace.selectNextItem()
        #expect(workspace.surface == Self.desktop)
        workspace.openSidebarItem(9)
        #expect(workspace.surface == Self.desktop)
        workspace.openSidebarItem(1)
        #expect(workspace.surface == Self.session("a"))
        workspace.selectPreviousItem()
        #expect(workspace.surface == Self.desktop)
        workspace.selectPreviousItem()
        #expect(workspace.surface == Self.session("b"))
        workspace.selectNextItem()
        #expect(workspace.surface == Self.desktop)
        workspace.close()
    }

    @Test func noItemsMeansNoMove() {
        let workspace = WorkspaceModel(directory: Self.directory(SentRecorder()))
        workspace.selectNextItem()
        workspace.selectPreviousItem()
        workspace.openSidebarItem(0)
        #expect(workspace.surface == nil)
        #expect(workspace.goItemTitle(1) == "Item 1")
    }

    @Test func terminalCommandsNeedATerminal() async throws {
        let workspace = try await readyWorkspace(SentRecorder())
        #expect(!workspace.hasTerminalSurface)
        workspace.open(Self.desktop)
        #expect(!workspace.hasTerminalSurface)
        workspace.adjustFont(1)
        workspace.resetFont()
        workspace.requestFind()
        workspace.open(Self.session("a"))
        #expect(workspace.hasTerminalSurface)
        workspace.close()
    }

    @Test func fontShortcutsNeverClaim() async throws {
        TerminalFontSize.clearDeviceSize()
        defer { TerminalFontSize.clearDeviceSize() }
        let recorder = SentRecorder()
        let workspace = try await readyWorkspace(recorder)
        workspace.open(Self.session("a"))
        let model = try #require(workspace.terminalModel(for: Self.session("a")))
        #expect(await wait { model.status == .live })
        let start = model.fontSize
        workspace.adjustFont(1)
        #expect(model.fontSize == start + 1)
        #expect(model.pinchHUD == "\(start + 1) pt")
        workspace.adjustFont(-1)
        #expect(model.fontSize == start)
        workspace.adjustFont(2)
        workspace.resetFont()
        #expect(model.fontSize == start)
        try await Task.sleep(for: .milliseconds(300))
        let claims = recorder.binaryFrames(startingWith: 0x11).filter { $0.count >= 6 && $0[$0.startIndex + 5] & 0x01 != 0 }
        #expect(claims.isEmpty)
        workspace.close()
    }
}
