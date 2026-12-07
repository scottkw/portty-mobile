import Testing
@testable import PorttyKit

@Suite("ViewerEventTests")
struct ViewerEventTests {
    @Test(arguments: [
        ("connecting", DesktopPageStatus.connecting),
        ("streaming", .streaming),
        ("reconnecting", .reconnecting),
        ("unreachable", .unreachable),
        ("token_rejected", .tokenRejected),
        ("desktop_off", .desktopOff),
        ("other_account", .otherAccount),
        ("melted", .unknown("melted")),
    ])
    func status(kind: String, expected: DesktopPageStatus) throws {
        #expect(try ViewerEvent.decode(name: "status", json: #"{"s":"\#(kind)"}"#) == .status(expected))
    }

    /// Guest only (plan 05-04): the page's guest_final status carries its reason; the lease names only `other`.
    @Test func guestFinalAndLease() throws {
        #expect(try ViewerEvent.decode(name: "status", json: #"{"s":"guest_final","reason":"denied"}"#) == .guestFinal(reason: "denied"))
        #expect(try ViewerEvent.decode(name: "status", json: #"{"s":"guest_final"}"#) == .guestFinal(reason: ""))
        #expect(try ViewerEvent.decode(name: "lease", json: #"{"state":"other","name":"Ada"}"#) == .lease(GuestLease(state: .other, name: "Ada")))
        #expect(try ViewerEvent.decode(name: "lease", json: #"{"state":"owner","name":"Ada"}"#) == .lease(GuestLease(state: .owner, name: "")))
        for state in ["you", "physical", "unavailable", "free"] {
            #expect(try ViewerEvent.decode(name: "lease", json: #"{"state":"\#(state)","name":""}"#) == .lease(GuestLease(state: GuestLeaseState(rawValue: state)!, name: "")))
        }
        for json in [#"{}"#, #"{"state":"bogus"}"#, #"{"state":3}"#] {
            #expect(try ViewerEvent.decode(name: "lease", json: json) == .unknown("lease"))
        }
    }

    @Test func picture() throws {
        #expect(try ViewerEvent.decode(name: "picture", json: #"{"on":true}"#) == .picture(true))
        #expect(try ViewerEvent.decode(name: "picture", json: #"{"on":false}"#) == .picture(false))
    }

    /// Phase 6 laptop layout: a pointer-style tap on the stage (the page throttles it). Payload-free like needsPlay.
    @Test func stageTapDecodes() throws {
        #expect(try ViewerInbound.decode(#"{"v":1,"t":"event","e":"stageTap","d":{}}"#) == .event(name: "stageTap", json: "{}"))
        #expect(try ViewerEvent.decode(name: "stageTap", json: "{}") == .stageTap)
        #expect(try ViewerEvent.decode(name: "stageTap", json: #"{"x":1}"#) == .stageTap)
        #expect(try ViewerEvent.decode(name: "stageTapped", json: "{}") == .unknown("stageTapped"))
    }

    @Test func needsPlayAndProbe() throws {
        #expect(try ViewerEvent.decode(name: "needsPlay", json: "{}") == .needsPlay)
        #expect(
            try ViewerEvent.decode(name: "probe", json: #"{"frames":12,"h264":true,"rtc":true,"secure":true}"#)
                == .probe(ViewerProbe(secure: true, rtc: true, h264: true, frames: 12)))
    }

    @Test(arguments: [
        ("needs_permission", DesktopMacState.needsPermission),
        ("awaiting_approval", .awaitingApproval),
        ("display_asleep", .displayAsleep),
        ("capture_paused", .capturePaused),
        ("locked", .locked),
        ("streaming", .streaming),
        ("idle", .idle),
        ("off", .off),
        ("melting", .unknown("melting")),
    ])
    func macState(kind: String, expected: DesktopMacState) throws {
        #expect(try ViewerEvent.decode(name: "state", json: #"{"s":"\#(kind)"}"#) == .state(expected, locked: expected == .locked))
    }

    /// The Mac viewer's reading of a lock: the flag on any state, or the locked state.
    @Test func stateCarriesTheLockedFlag() throws {
        #expect(try ViewerEvent.decode(name: "state", json: #"{"s":"streaming","locked":true}"#) == .state(.streaming, locked: true))
        #expect(try ViewerEvent.decode(name: "state", json: #"{"s":"locked","locked":false}"#) == .state(.locked, locked: true))
        #expect(try ViewerEvent.decode(name: "state", json: #"{"s":"idle","locked":false}"#) == .state(.idle, locked: false))
    }

    @Test func unlockStatuses() throws {
        #expect(try ViewerEvent.decode(
            name: "unlock", json: #"{"state":"rate_limited","failures":1,"waitMs":3000,"reason":"","byPortty":false}"#)
            == .unlock(UnlockStatus(state: .rateLimited, failures: 1, waitMs: 3000)))
        #expect(try ViewerEvent.decode(
            name: "unlock", json: #"{"state":"refused","failures":0,"waitMs":0,"reason":"caps_lock","byPortty":false}"#)
            == .unlock(UnlockStatus(state: .refused, reason: .capsLock)))
        #expect(try ViewerEvent.decode(name: "unlock", json: #"{"state":"unlocked","byPortty":true}"#)
            == .unlock(UnlockStatus(state: .unlocked, byPortty: true)))
        // Out-of-range numbers and unknown reasons are bounded, as the forked client bounds them.
        #expect(try ViewerEvent.decode(
            name: "unlock", json: #"{"state":"paused","failures":-2,"waitMs":99999999,"reason":"gremlins"}"#)
            == .unlock(UnlockStatus(state: .paused, failures: 0, waitMs: UnlockStatus.maxWaitMs)))
    }

    @Test func qualityLocalNetworkAndControl() throws {
        #expect(try ViewerEvent.decode(name: "quality", json: #"{"slow":true}"#) == .quality(slow: true))
        #expect(try ViewerEvent.decode(name: "quality", json: #"{"slow":false}"#) == .quality(slow: false))
        #expect(try ViewerEvent.decode(name: "localNetwork", json: #"{"blocked":true}"#) == .localNetwork(blocked: true))
        #expect(try ViewerEvent.decode(name: "control", json: #"{"heldAtMac":false}"#) == .control(heldAtMac: false))
    }

    @Test func soundAndRights() throws {
        #expect(try ViewerEvent.decode(name: "sound", json: #"{"on":false,"refused":true,"unavailable":false}"#)
            == .sound(on: false, refused: true, unavailable: false))
        #expect(try ViewerEvent.decode(
            name: "rights", json: #"{"control":true,"clipboard":false,"surface":true,"unlock":false,"audio":true}"#)
            == .rights(DesktopRights(control: true, clipboard: false, surface: true, unlock: false, audio: true)))
    }

    private static let rightsFields = #""control":true,"clipboard":false,"surface":true,"unlock":false,"audio":true"#

    private static func shortcuts(_ json: String) throws -> [String: HostShortcut]? {
        guard case .rights(let rights) = try ViewerEvent.decode(name: "rights", json: "{\(rightsFields),\(json)}")
        else { Issue.record("not a rights event"); return nil }
        return rights.shortcuts
    }

    @Test func rightsWithoutShortcutsHaveNone() throws {
        guard case .rights(let rights) = try ViewerEvent.decode(name: "rights", json: "{\(Self.rightsFields)}") else {
            Issue.record("not a rights event"); return
        }
        #expect(rights.shortcuts == nil)
    }

    @Test func rightsCarryTheMacsShortcuts() throws {
        let json = #""shortcuts":{"spaceLeft":{"keys":["ControlLeft","MetaLeft","ArrowLeft"],"enabled":true},"spaceRight":{"keys":["ControlLeft","MetaLeft","ArrowRight"],"enabled":true}}"#
        #expect(try Self.shortcuts(json) == [
            "spaceLeft": HostShortcut(keys: ["ControlLeft", "MetaLeft", "ArrowLeft"], enabled: true),
            "spaceRight": HostShortcut(keys: ["ControlLeft", "MetaLeft", "ArrowRight"], enabled: true),
        ])
    }

    @Test func rightsKeepGoodShortcutsAndSkipBadOnes() throws {
        let json = #""shortcuts":{"spaceLeft":{"keys":[],"enabled":false},"a":{"keys":[1],"enabled":true},"b":{"keys":["KeyA"],"enabled":1},"c":{"keys":["A","B","C","D","E","F","G"],"enabled":true},"d":{"keys":["Key A"],"enabled":true},"e":{"enabled":true},"f":"x"}"#
        #expect(try Self.shortcuts(json) == ["spaceLeft": HostShortcut(keys: [], enabled: false)])
        // Not an object: no map, and the rights still decode.
        #expect(try Self.shortcuts(#""shortcuts":[1,2]"#) == nil)
        #expect(try Self.shortcuts(#""shortcuts":"x""#) == nil)
    }

    @Test func rightsBooleansStayStrictWithShortcuts() {
        #expect(throws: ViewerBridgeError.malformed) {
            try ViewerEvent.decode(
                name: "rights", json: #"{"control":1,"clipboard":false,"surface":true,"unlock":false,"audio":true,"shortcuts":{}}"#)
        }
    }

    @Test func surfacesAreDecodedWithCleanedNames() throws {
        let json = #"{"displays":[{"id":1,"name":"Main Display","w":1470,"h":956,"main":true}],"windows":[{"id":4242,"name":"Terminal\u0007 \u2014  zsh"}]}"#
        #expect(try ViewerEvent.decode(name: "surfaces", json: json) == .surfaces(DesktopSurfaceList(
            displays: [.init(id: 1, name: "Main Display")], windows: [.init(id: 4242, name: "Terminal \u{2014} zsh")])))
        #expect(try ViewerEvent.decode(name: "surfaces", json: #"{"displays":[],"windows":[]}"#)
            == .surfaces(DesktopSurfaceList(displays: [], windows: [])))
        #expect(try ViewerEvent.decode(name: "surfacesFailed", json: "{}") == .surfacesFailed)
    }

    @Test func surfaceSelectFailedAndInputBlocked() throws {
        #expect(try ViewerEvent.decode(name: "surface", json: #"{"kind":"window","id":4242,"name":"Terminal","reason":""}"#)
            == .surface(DesktopSurface(kind: .window, id: 4242, name: "Terminal", reason: .none)))
        #expect(try ViewerEvent.decode(name: "surface", json: #"{"kind":"display","id":1,"name":"Main Display","reason":"window_closed"}"#)
            == .surface(DesktopSurface(kind: .display, id: 1, name: "Main Display", reason: .windowClosed)))
        #expect(try ViewerEvent.decode(name: "surface", json: #"{"kind":"display","id":1,"name":"","reason":"display_gone"}"#)
            == .surface(DesktopSurface(kind: .display, id: 1, name: "", reason: .displayGone)))
        #expect(try ViewerEvent.decode(name: "selectFailed", json: "{}") == .selectFailed)
        #expect(try ViewerEvent.decode(name: "inputBlocked", json: #"{"reason":"viewOnly"}"#) == .inputBlocked(reason: "viewOnly"))
        #expect(try ViewerEvent.decode(name: "inputBlocked", json: #"{"reason":"locked"}"#) == .inputBlocked(reason: "locked"))
        #expect(try ViewerEvent.decode(name: "zoom", json: #"{"scale":2.5,"fit":false}"#) == .zoom(scale: 2.5, fit: false))
        #expect(try ViewerEvent.decode(name: "zoom", json: #"{"scale":1,"fit":true}"#) == .zoom(scale: 1, fit: true))
        // Outside the page's 1x..5x is clamped.
        #expect(try ViewerEvent.decode(name: "zoom", json: #"{"scale":40,"fit":false}"#) == .zoom(scale: 5, fit: false))
    }

    @Test func clipKeepsTextOnlyForACopiedCopy() throws {
        #expect(try ViewerEvent.decode(name: "clip", json: #"{"op":"copy","outcome":"copied","text":"from the Mac"}"#)
            == .clip(op: .copy, outcome: .copied, text: "from the Mac"))
        #expect(try ViewerEvent.decode(name: "clip", json: #"{"op":"copy","outcome":"hidden"}"#)
            == .clip(op: .copy, outcome: .hidden, text: nil))
        #expect(try ViewerEvent.decode(name: "clip", json: #"{"op":"copy","outcome":"approval","text":"stray"}"#)
            == .clip(op: .copy, outcome: .approval, text: nil))
        #expect(try ViewerEvent.decode(name: "clip", json: #"{"op":"paste","outcome":"sent","text":"stray"}"#)
            == .clip(op: .paste, outcome: .sent, text: nil))
        // Copied without its text copied nothing; an outcome this build does not know is failed.
        #expect(try ViewerEvent.decode(name: "clip", json: #"{"op":"copy","outcome":"copied"}"#)
            == .clip(op: .copy, outcome: .failed, text: nil))
        #expect(try ViewerEvent.decode(name: "clip", json: #"{"op":"paste","outcome":"later"}"#)
            == .clip(op: .paste, outcome: .failed, text: nil))
    }

    @Test func inputProbeKeepsOnlyAShortNameFreeSummary() throws {
        for summary in ["move", "btn:0:d", "key:KeyA:u", "text:12", "unlock", "paste", "hb", String(repeating: "a", count: 64)] {
            #expect(try ViewerEvent.decode(name: "inputProbe", json: #"{"s":"\#(summary)"}"#) == .inputProbe(summary))
        }
        for json in [#"{"s":""}"#, #"{"s":3}"#, "{}", #"{"s":"key a"}"#, #"{"s":"text:héllo"}"#, #"{"s":"a/b"}"#,
                     #"{"s":"\#(String(repeating: "a", count: 65))"}"#] {
            #expect(throws: ViewerBridgeError.malformed) { try ViewerEvent.decode(name: "inputProbe", json: json) }
        }
    }

    @Test func unknownNameIsIgnoredNotRejected() throws {
        #expect(try ViewerEvent.decode(name: "preview", json: #"{"x":1}"#) == .unknown("preview"))
    }

    @Test(arguments: [
        ("status", "{}"),
        ("status", #"{"s":3}"#),
        ("picture", #"{"on":1}"#),
        ("picture", #"{"on":"yes"}"#),
        ("picture", "{}"),
        ("probe", #"{"frames":"x"}"#),
        ("status", "not json"),
        ("status", "[]"),
        ("state", "{}"),
        ("state", #"{"s":true}"#),
        ("state", #"{"s":"idle","locked":1}"#),
        ("unlock", "{}"),
        ("unlock", #"{"state":"melting"}"#),
        ("unlock", #"{"state":"unlocked","byPortty":"yes"}"#),
        ("quality", #"{"slow":1}"#),
        ("localNetwork", "{}"),
        ("control", #"{"heldAtMac":"yes"}"#),
        ("sound", #"{"on":true}"#),
        ("surfaces", #"{"displays":[{"id":"1","name":"x"}],"windows":[]}"#),
        ("surfaces", #"{"displays":[{"id":1.5,"name":"x"}],"windows":[]}"#),
        ("surfaces", #"{"displays":[]}"#),
        ("surface", #"{"kind":"tab","id":1,"name":"x","reason":""}"#),
        ("surface", #"{"kind":"display","id":1,"name":3,"reason":""}"#),
        ("inputBlocked", "{}"),
        ("zoom", #"{"scale":"2","fit":false}"#),
        ("zoom", #"{"scale":2,"fit":0}"#),
        ("clip", #"{"op":"cut","outcome":"copied"}"#),
        ("clip", #"{"op":"copy"}"#),
        ("rights", #"{"control":1,"clipboard":false,"surface":false,"unlock":false,"audio":false}"#),
    ])
    func malformed(name: String, json: String) {
        #expect(throws: ViewerBridgeError.malformed) { try ViewerEvent.decode(name: name, json: json) }
    }
}
