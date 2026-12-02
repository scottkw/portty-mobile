import CoreText
import Foundation
import PorttyKit
import SwiftTerm
import Testing
import UIKit
@testable import Portty

@MainActor
@Suite("TerminalSessionModelTests")
struct TerminalSessionModelTests {
    private static let grid8024 = ScriptStep.server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18])))
    private static func meta(_ json: String) -> ScriptStep { .server(.binary(Data([0x20]) + Data(json.utf8))) }
    private static func output(_ text: String) -> ScriptStep { .server(.binary(Data([0x01]) + Data(text.utf8))) }
    /// Grid, full replay of `demo$ `, ring end at offset 7: the session is live after this.
    private static let opening = [grid8024, meta(#"{"replay":"full"}"#), output("demo$ "), meta(#"{"offset":7}"#)]

    private static func script(
        _ terminal: [ScriptStep], perms: String = "read,write", font: TerminalFont? = nil, sessionID: String = "s1"
    ) -> MacScript {
        MacScript(
            probe: MacProbe(
                sessions: [SessionMeta(id: sessionID, name: "build", status: "running", url: "https://mac.example.invalid:7444/sessions/\(sessionID)")],
                desktopAlways: false),
            sessionCaps: [sessionID: "CAP"],
            desktopCap: nil,
            terminal: terminal,
            desktop: [],
            sessionInfo: [sessionID: SessionInfo(id: sessionID, name: "build", status: "running", hostname: "scripted", perms: perms)],
            terminalFont: font
        )
    }

    /// A defaults database of its own, so the device font size never leaks between tests or into the app.
    private static func freshDefaults() -> UserDefaults {
        let name = "TerminalSessionModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private static func model(
        _ script: MacScript, recorder: SentRecorder = SentRecorder(), failsPluginConfig: Bool = false,
        defaults: UserDefaults = freshDefaults(), sessionID: String = "s1"
    ) throws -> TerminalSessionModel {
        let backend = RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder, failsPluginConfig: failsPluginConfig)
        let route = SessionRoute(host: try MacHost("mac.example.invalid"), sessionID: sessionID, sessionName: "build")
        return TerminalSessionModel(route: route, backend: backend, defaults: defaults)
    }

    /// Polls until `condition` holds. The deadline only bounds a failure: the full parallel run shares one main actor,
    /// so a state change can take several seconds to land (5 s timed out there).
    private func wait(_ timeout: Duration = .seconds(60), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func firstRow(_ model: TerminalSessionModel) -> String {
        model.terminalView.visibleRowsText(0..<1).first ?? ""
    }

    // MARK: Task 1

    @Test func liveThenShareStoppedIsFinalWithNoFurtherConnect() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(Self.script(Self.opening + [.close(code: 1000, reason: "share stopped")]), recorder: recorder)
        #expect(model.status == .connecting)
        await model.run()
        #expect(await wait { model.status == .final(.shareStopped) })
        #expect(firstRow(model).hasPrefix("demo$ "))
        try await Task.sleep(for: .milliseconds(300))
        #expect(recorder.resumes.count == 1)
        await model.stop()
    }

    @Test func typedBytesReachTheMacInOrder() async throws {
        let recorder = SentRecorder()
        let typed: [ScriptStep] = ["a", "b", "c"].map { char in
            .expectClient("typed \(char)", { $0 == .binary(Data([0x10]) + Data(char.utf8)) })
        }
        let model = try Self.model(Self.script(Self.opening + typed + [Self.output("abc")]), recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live })
        model.terminalView.send(txt: "a")
        model.terminalView.send(txt: "b")
        model.terminalView.send(txt: "c")
        #expect(await wait { firstRow(model).hasPrefix("demo$ abc") })
        #expect(recorder.binaryFrames(startingWith: 0x10) == [Data([0x10, 0x61]), Data([0x10, 0x62]), Data([0x10, 0x63])])
        await model.stop()
    }

    @Test func readOnlySessionNeverSendsInput() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(Self.script(Self.opening, perms: "read"), recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live })
        #expect(model.isReadOnly)
        model.terminalView.send(txt: "x")
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.binaryFrames(startingWith: 0x10).isEmpty)
        #expect(model.status == .live)
        // IN-01: a read-only viewer never claims, from a pinch or Fit to Screen.
        #expect(!model.claim(GridSize(cols: 80, rows: 24)))
        model.pinchEnded(fontSize: 20)
        #expect(model.pinchHUD == nil)
        await model.stop()
    }

    @Test func macFontWithAnUnknownFamilyGivesSystemMonoAtTheMacSize() async throws {
        let model = try Self.model(Self.script(Self.opening, font: TerminalFont(family: "NoSuchFont", size: 18)))
        await model.run()
        #expect(await wait { model.status == .live })
        #expect(model.fontSize == 18)
        let expected = UIFont.monospacedSystemFont(ofSize: 18, weight: .regular)
        #expect(model.terminalView.font.fontName == expected.fontName)
        #expect(model.terminalView.font.pointSize == 18)
        let dimensions = model.terminalView.terminalDimensions
        #expect(dimensions.cols == 80 && dimensions.rows == 24)

        // A font change after the grid is known keeps the emulator at the host grid.
        model.handle(.terminalFont(TerminalFont(family: "", size: 11)))
        #expect(model.fontSize == 11)
        let after = model.terminalView.terminalDimensions
        #expect(after.cols == 80 && after.rows == 24)
        await model.stop()
    }

    @Test func pluginConfigFailureKeepsTheDefaultFontAndTheSessionLive() async throws {
        let model = try Self.model(Self.script(Self.opening, font: TerminalFont(family: "", size: 20)), failsPluginConfig: true)
        await model.run()
        #expect(await wait { model.status == .live })
        #expect(model.fontSize == FitMaths.defaultFontSize)
        #expect(model.macFont == nil)
        await model.stop()
    }

    @Test func resetEmulatorReappliesThePalette() throws {
        let model = try Self.model(Self.script(Self.opening))
        model.applyAppearance(.dark)
        let background = UIColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255, alpha: 1)
        #expect(model.terminalView.nativeBackgroundColor == background)
        #expect(model.prefersDarkChrome)
        model.terminalView.nativeBackgroundColor = .red
        model.handle(.resetEmulator)
        #expect(model.terminalView.nativeBackgroundColor == background)
        model.applyAppearance(.light)
        #expect(model.terminalView.nativeBackgroundColor == .white || model.terminalView.nativeBackgroundColor == UIColor(red: 1, green: 1, blue: 1, alpha: 1))
        #expect(!model.prefersDarkChrome)
    }

    @Test(arguments: [
        ("https://example.invalid/a", true), ("http://example.invalid", true), ("mailto:someone@example.invalid", true),
        ("HTTPS://example.invalid", true), ("tel:5551234", false), ("sms:5551234", false), ("file:///etc/hosts", false),
        ("javascript:alert(1)", false), ("prefs:root=General", false), ("myapp://open", false),
    ])
    func linksOpenOnlyForWebAndMail(link: String, allowed: Bool) throws {
        let url = try #require(URL(string: link))
        #expect(TerminalSessionModel.allowsOpening(url) == allowed)
    }

    @Test func clipboardReadIsRefusedAndWritesAreBoundedUTF8() throws {
        let model = try Self.model(Self.script(Self.opening))
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        model.pasteboard = pasteboard
        #expect(model.clipboardRead(source: model.terminalView) == nil)

        model.clipboardCopy(source: model.terminalView, content: Data([0xFF, 0xFE, 0x00]))
        #expect(pasteboard.string == nil)
        #expect(model.toast == nil)
        model.clipboardCopy(source: model.terminalView, content: Data(repeating: 0x61, count: (1 << 20) + 1))
        #expect(pasteboard.string == nil)
        #expect(model.toast == nil)

        model.clipboardCopy(source: model.terminalView, content: Data("héllo".utf8))
        #expect(pasteboard.string == "héllo")
        #expect(model.toast == "Copied")
    }

    @Test func pinchStoresTheDeviceSizeAndClaimsOnce() async throws {
        let isClaim: @Sendable (WireMessage) -> Bool = { message in
            guard case .binary(let data) = message else { return false }
            return data.count == 6 && data[0] == 0x11 && data[5] == 0x01
        }
        let recorder = SentRecorder()
        let defaults = Self.freshDefaults()
        let model = try Self.model(Self.script(Self.opening + [.expectClient("claim", isClaim)]), recorder: recorder, defaults: defaults)
        await model.run()
        #expect(await wait { model.status == .live })
        model.container.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        model.container.layoutIfNeeded()
        model.pinchEnded(fontSize: 20)
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == 20)
        #expect(await wait { recorder.binaryFrames(startingWith: 0x11).count == 1 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.binaryFrames(startingWith: 0x11).count == 1)
        await model.stop()
    }

    // MARK: Task 2: store and wake

    private static func route(_ sessionID: String, host: String = "mac.example.invalid") throws -> SessionRoute {
        SessionRoute(host: try MacHost(host), sessionID: sessionID, sessionName: "build")
    }

    private static func backend(_ script: MacScript, _ recorder: SentRecorder = SentRecorder()) -> any MacBackend {
        RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder)
    }

    @Test func storeReturnsOneModelPerHostAndSession() throws {
        let store = TerminalSessionStore()
        let script = Self.script(Self.opening)
        let first = store.model(for: try Self.route("s1"), makeBackend: { Self.backend(script) })
        let again = store.model(for: try Self.route("s1"), makeBackend: { Self.backend(script) })
        let other = store.model(for: try Self.route("s2"), makeBackend: { Self.backend(script) })
        let otherMac = store.model(for: try Self.route("s1", host: "other.example.invalid"), makeBackend: { Self.backend(script) })
        #expect(first === again)
        #expect(first !== other)
        #expect(first !== otherMac)
    }

    @Test func reopeningShowsTheLastScreenAtOnceAndResumes() async throws {
        let store = TerminalSessionStore()
        let recorder = SentRecorder()
        let script = Self.script(Self.opening)
        let route = try Self.route("s1")
        let model = store.model(for: route, makeBackend: { Self.backend(script, recorder) })
        await model.run()
        #expect(await wait { firstRow(model).hasPrefix("demo$ ") && model.status == .live })
        let view = model.terminalView
        await model.stop()

        let reopened = store.model(for: route, makeBackend: { Self.backend(script, recorder) })
        #expect(reopened === model)
        #expect(reopened.terminalView === view)
        #expect(firstRow(reopened).hasPrefix("demo$ "))
        await reopened.run()
        #expect(await wait { recorder.resumes.count == 2 })
        #expect(recorder.resumes == [nil, 7])
        #expect(await wait { reopened.status == .live })
        await reopened.stop()
    }

    @Test func aFifthSessionEvictsTheLeastRecentlyUsed() async throws {
        let store = TerminalSessionStore()
        #expect(store.capacity == 4)
        var models: [TerminalSessionModel] = []
        for id in ["s1", "s2", "s3", "s4"] {
            let script = Self.script(Self.opening, sessionID: id)
            let model = store.model(for: try Self.route(id), makeBackend: { Self.backend(script) })
            await model.run()
            models.append(model)
        }
        // Touch s1 so s2 becomes the oldest.
        let s1Script = Self.script(Self.opening, sessionID: "s1")
        #expect(store.model(for: try Self.route("s1"), makeBackend: { Self.backend(s1Script) }) === models[0])
        let s5Script = Self.script(Self.opening, sessionID: "s5")
        _ = store.model(for: try Self.route("s5"), makeBackend: { Self.backend(s5Script) })
        #expect(store.count == 4)
        #expect(await wait { !models[1].isRunning })
        let s2Script = Self.script(Self.opening, sessionID: "s2")
        #expect(store.model(for: try Self.route("s2"), makeBackend: { Self.backend(s2Script) }) !== models[1])
        #expect(models[0].isRunning)
        for model in models { await model.stop() }
    }

    @Test func wakeAllProbesOpenSessionsOnly() async throws {
        let store = TerminalSessionStore()
        let isPing: @Sendable (WireMessage) -> Bool = { $0 == .binary(Data([0x12])) }
        let openRecorder = SentRecorder()
        let openScript = Self.script(Self.opening + [.expectClient("probe", isPing), .server(.binary(Data([0x04])))])
        let open = store.model(for: try Self.route("s1"), makeBackend: { Self.backend(openScript, openRecorder) })
        let stoppedRecorder = SentRecorder()
        let stoppedScript = Self.script(Self.opening, sessionID: "s2")
        let stopped = store.model(for: try Self.route("s2"), makeBackend: { Self.backend(stoppedScript, stoppedRecorder) })
        await open.run()
        await stopped.run()
        #expect(await wait { open.status == .live && stopped.status == .live })
        await stopped.stop()
        let dialsBefore = stoppedRecorder.resumes.count

        store.wakeAll(.foreground)
        #expect(await wait { openRecorder.binaryFrames(startingWith: 0x12).count == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(stoppedRecorder.messages.isEmpty)
        #expect(stoppedRecorder.resumes.count == dialsBefore)
        await open.stop()
    }

    // MARK: Task 3: presentation

    private static func present(
        _ status: TerminalSessionModel.Status, rendered: Bool = true, readOnly: Bool = false, banner: Bool = false,
        stillTrying: Bool = false, backOnline: Bool = false, lastScreen: Bool = false
    ) -> TerminalPresentation {
        TerminalPresentation.make(
            status: status, hasRendered: rendered, isReadOnly: readOnly, bannerVisible: banner, stillTrying: stillTrying,
            sessionName: "build", backOnline: backOnline, showsLastScreen: lastScreen)
    }

    @Test func connectingWithNothingRenderedShowsTheOverlay() {
        let first = Self.present(.connecting, rendered: false)
        #expect(first.statusWord == "Connecting...")
        #expect(first.dotRole == .neutral)
        #expect(first.showsConnectingOverlay)
        #expect(first.connectingText == "Connecting to build...")
        #expect(first.banner == nil && first.finalContent == nil)
        // A reopened session keeps its last screen instead.
        #expect(!Self.present(.connecting, rendered: true).showsConnectingOverlay)
    }

    @Test func liveReadOnly() {
        let p = Self.present(.live, readOnly: true)
        #expect(p.statusWord == "Live · Read-only")
        #expect(p.dotRole == .good)
        #expect(p.banner == nil)
        #expect(Self.present(.live).statusWord == "Live")
    }

    @Test func reconnectingBannerTiming() {
        let early = Self.present(.reconnecting)
        #expect(early.statusWord == "Reconnecting...")
        #expect(early.dotRole == .attention)
        #expect(early.banner == nil)
        #expect(Self.present(.reconnecting, banner: true).banner
            == .init(title: "Reconnecting...", body: "Typing resumes when the session is back.", role: .attention))
        #expect(Self.present(.reconnecting, banner: true, stillTrying: true).banner
            == .init(title: "Still trying.", body: "Check that Tailscale is on and the Mac is awake.", role: .attention))
        #expect(Self.present(.live, backOnline: true).banner == .init(title: "Back online", body: nil, role: .good))
    }

    @Test func finalStates() {
        let off = Self.present(.final(.shareStopped))
        #expect(off.statusWord == "Sharing off")
        #expect(off.dotRole == .neutral)
        #expect(off.finalContent == .init(
            title: "Sharing was turned off",
            body: "The Mac stopped sharing this session. Turn sharing back on in Portty on the Mac, then open it again.",
            primary: .backToMacs, secondary: nil))

        let ended = Self.present(.final(.sessionEnded))
        #expect(ended.statusWord == "Ended")
        #expect(ended.finalContent == .init(
            title: "Session ended", body: "This session was closed on the Mac.", primary: .backToMacs, secondary: .showLastScreen))
        let lastScreen = Self.present(.final(.sessionEnded), lastScreen: true)
        #expect(lastScreen.finalContent == nil)
        #expect(lastScreen.statusWord == "Ended")

        let other = Self.present(.final(.otherAccount))
        #expect(other.statusWord == "Account mismatch")
        #expect(other.dotRole == .attention)
        #expect(other.finalContent == .init(
            title: "Different Tailscale account",
            body: "This Mac only accepts devices signed in to the same Tailscale account. Sign in to the same account in the Tailscale app, then reconnect.",
            primary: .reconnectSession, secondary: .backToMacs))
    }

    @Test func backOnlineFollowsAReconnectThatShowedTheBanner() throws {
        let model = try Self.model(Self.script(Self.opening))
        model.handle(.state(.open))
        #expect(!model.backOnline)
        model.handle(.state(.reconnecting(attempt: 0)))
        model.handle(.bannerVisible(true))
        model.handle(.bannerVisible(false))
        model.handle(.state(.open))
        #expect(model.backOnline)
        #expect(model.presentation.banner?.title == "Back online")
    }

    /// WR-01: a relay that stopped under a visible screen must not leave it saying "Live".
    @Test func aStoppedRelayNeverShowsLive() throws {
        let model = try Self.model(Self.script(Self.opening))
        model.handle(.state(.open))
        model.handle(.state(.stopped))
        #expect(model.status == .connecting)
        #expect(model.presentation.statusWord != "Live")
    }

    @Test func sessionEndedCloseGivesTheSessionEndedPresentation() async throws {
        let model = try Self.model(Self.script(Self.opening + [.close(code: 1000, reason: "session ended")]))
        await model.run()
        #expect(await wait { model.status == .final(.sessionEnded) })
        #expect(model.presentation.finalContent?.title == "Session ended")
        #expect(model.presentation.statusWord == "Ended")
        await model.stop()
    }

    /// Device finding 5: prompt icons rendered as "?" because the live terminal had no glyph fallback. These are the
    /// Powerlevel10k nerdfont-v3 icons before the path (os_icon, dir, vcs, lock) and Starship's defaults.
    @Test(arguments: [
        0xF179, 0xF015, 0xF07C, 0xF115, 0xF023, 0xF126, 0xF1D3, 0xF113, 0xE0A0, 0xF418, 0xF0035, 0xF033E, 0xE718,
    ] as [UInt32])
    func promptIconsResolveToTheBundledSymbols(codePoint: UInt32) throws {
        let model = try Self.model(Self.script(Self.opening))
        let provider = try #require(model.terminalView.glyphFallbackProvider as? NerdSymbolsFallback)
        let scalar = try #require(Unicode.Scalar(codePoint))
        #expect(provider.placementPolicy(for: scalar) != nil)
        let font = try #require(provider.fallbackFont(forPointSize: 14))
        var units = Array(String(scalar).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        #expect(CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count))
        // The system monospaced font cannot draw it, which is why the fallback is needed.
        let mono = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular) as CTFont
        #expect(!CTFontGetGlyphsForCharacters(mono, &units, &glyphs, units.count))
    }

    /// Font Logos (U+F300 to U+F385) was stripped on purpose for licensing (plan 02-07); a prompt using it stays a box.
    @Test func fontLogosStayUnclaimed() throws {
        let model = try Self.model(Self.script(Self.opening))
        let provider = try #require(model.terminalView.glyphFallbackProvider as? NerdSymbolsFallback)
        #expect(provider.placementPolicy(for: Unicode.Scalar(0xF302)!) == nil)
    }
}
