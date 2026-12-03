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
        ("guest_final", .unknown("guest_final")),
    ])
    func status(kind: String, expected: DesktopPageStatus) throws {
        #expect(try ViewerEvent.decode(name: "status", json: #"{"s":"\#(kind)"}"#) == .status(expected))
    }

    @Test func picture() throws {
        #expect(try ViewerEvent.decode(name: "picture", json: #"{"on":true}"#) == .picture(true))
        #expect(try ViewerEvent.decode(name: "picture", json: #"{"on":false}"#) == .picture(false))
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
        #expect(try ViewerEvent.decode(name: "state", json: #"{"s":"\#(kind)"}"#) == .state(expected))
    }

    @Test func unknownNameIsIgnoredNotRejected() throws {
        #expect(try ViewerEvent.decode(name: "quality", json: #"{"slow":true}"#) == .unknown("quality"))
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
    ])
    func malformed(name: String, json: String) {
        #expect(throws: ViewerBridgeError.malformed) { try ViewerEvent.decode(name: name, json: json) }
    }
}
