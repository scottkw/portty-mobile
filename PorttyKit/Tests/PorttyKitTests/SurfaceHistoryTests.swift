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

    @Test func roundTripsAndRejectsBadData() {
        var history = SurfaceHistory()
        history.opened(Self.session("a"))
        #expect(SurfaceHistory.decode(history.encoded()) == history)
        #expect(SurfaceHistory.decode(nil) == SurfaceHistory())
        #expect(SurfaceHistory.decode(Data("junk".utf8)) == SurfaceHistory())
        #expect(SurfaceHistory.decode(Data(#"{"v":2,"recents":[]}"#.utf8)) == SurfaceHistory())
    }
}
