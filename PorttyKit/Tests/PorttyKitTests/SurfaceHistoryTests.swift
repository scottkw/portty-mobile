import Foundation
import Testing
@testable import PorttyKit

@Suite("SurfaceHistoryTests")
struct SurfaceHistoryTests {
    private static let hostA = try! MacHost("studio.tailnet.invalid")
    private static func session(_ id: String) -> SurfaceRef { SurfaceRef(host: hostA, kind: .session(id: id)) }

    @Test func openedKeepsNewestFirstAndUnique() {
        var history = SurfaceHistory()
        history.opened(Self.session("a"))
        history.opened(Self.session("b"))
        #expect(history.lastSurface == Self.session("b"))
        #expect(history.recents == [Self.session("b"), Self.session("a")])
        history.opened(Self.session("a"))
        #expect(history.recents == [Self.session("a"), Self.session("b")])
    }

    @Test func recentsAreCapped() {
        var history = SurfaceHistory()
        for i in 0..<12 { history.opened(Self.session("s\(i)")) }
        #expect(history.recents.count == SurfaceHistory.maxRecents)
        #expect(history.recents.first == Self.session("s11"))
    }

    /// CONTEXT O-2: after Back to Macs the next launch shows the list; the recents stay for quick actions.
    @Test func returnedToListClearsOnlyTheLastSurface() {
        var history = SurfaceHistory()
        history.opened(Self.session("a"))
        history.returnedToList()
        #expect(history.lastSurface == nil)
        #expect(history.recents == [Self.session("a")])
    }

    // MARK: Quick actions (CONTEXT D-19, UI-SPEC Quick actions)

    private static let a = try! MacHost("a.tailnet.invalid")
    private static let b = try! MacHost("b.tailnet.invalid")
    private static let c = try! MacHost("c.tailnet.invalid")

    private static var hosts: [QuickActionHost] {
        [
            QuickActionHost(host: a, displayName: "a", sessions: [CachedSession(id: "s1", name: "build"), CachedSession(id: "s2", name: "shell")],
                            desktopCapable: true),
            QuickActionHost(host: b, displayName: "b", sessions: [], desktopCapable: true),
            QuickActionHost(host: c, displayName: "c", sessions: [], desktopCapable: true),
        ]
    }

    private static func history(_ refs: [SurfaceRef]) -> SurfaceHistory {
        var history = SurfaceHistory()
        for ref in refs.reversed() { history.opened(ref) }
        return history
    }

    @Test func recentsFirstThenOtherDesktopsCappedAtFour() {
        let recents = [SurfaceRef(host: Self.a, kind: .session(id: "s2")), SurfaceRef(host: Self.b, kind: .desktop)]
        let items = ShortcutItemBuilder.items(history: Self.history(recents), hosts: Self.hosts)
        #expect(items.map(\.surface) == [
            SurfaceRef(host: Self.a, kind: .session(id: "s2")), SurfaceRef(host: Self.b, kind: .desktop),
            SurfaceRef(host: Self.a, kind: .desktop), SurfaceRef(host: Self.c, kind: .desktop),
        ])
        #expect(ShortcutItemBuilder.items(history: Self.history(recents), hosts: Self.hosts, limit: 3).count == 3)
    }

    @Test func itemFieldsComeFromTheCachedList() {
        let recents = [SurfaceRef(host: Self.a, kind: .session(id: "s2"))]
        let items = ShortcutItemBuilder.items(history: Self.history(recents), hosts: Self.hosts)
        #expect(items[0] == QuickActionItem(title: "shell", subtitle: "a", symbolName: "terminal", surface: recents[0]))
        #expect(items[1] == QuickActionItem(title: "Desktop", subtitle: "a", symbolName: "display",
                                            surface: SurfaceRef(host: Self.a, kind: .desktop)))
    }

    @Test func staleRecentsAreSkipped() {
        let gone = try! MacHost("gone.tailnet.invalid")
        let recents = [
            SurfaceRef(host: Self.a, kind: .session(id: "ended")), SurfaceRef(host: gone, kind: .session(id: "s1")),
            SurfaceRef(host: gone, kind: .desktop),
        ]
        let hosts = [QuickActionHost(host: Self.a, displayName: "a", sessions: [], desktopCapable: false)]
        #expect(ShortcutItemBuilder.items(history: Self.history(recents), hosts: hosts).isEmpty)
    }

    @Test func noHistoryAndNoDesktopsGivesNoItems() {
        let hosts = [QuickActionHost(host: Self.a, displayName: "a", sessions: [CachedSession(id: "s1", name: "build")], desktopCapable: false)]
        #expect(ShortcutItemBuilder.items(history: SurfaceHistory(), hosts: hosts).isEmpty)
        #expect(ShortcutItemBuilder.items(history: SurfaceHistory(), hosts: []).isEmpty)
    }

    @Test func roundTripsAndRejectsBadData() {
        var history = SurfaceHistory()
        history.opened(Self.session("a"))
        #expect(SurfaceHistory.decode(history.encoded()) == history)
        #expect(SurfaceHistory.decode(nil) == SurfaceHistory())
        #expect(SurfaceHistory.decode(Data("junk".utf8)) == SurfaceHistory())
        #expect(SurfaceHistory.decode(Data(#"{"v":2,"recents":[]}"#.utf8)) == SurfaceHistory())
    }
}
