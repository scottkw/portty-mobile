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

    private func wait(_ timeout: Duration = .seconds(5), until condition: () -> Bool) async -> Bool {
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
