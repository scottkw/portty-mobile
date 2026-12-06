import Foundation
import PorttyKit
import SwiftTerm
import Testing
import UIKit
@testable import Portty

@MainActor
@Suite("TerminalInputTests")
struct TerminalInputTests {
    private static let opening: [ScriptStep] = [
        .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
        .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
        .server(.binary(Data([0x01]) + Data("demo$ ".utf8))),
        .server(.binary(Data([0x20]) + Data(#"{"offset":7}"#.utf8))),
    ]

    private static func freshDefaults() -> UserDefaults {
        let name = "TerminalInputTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private static func model(
        perms: String = "read,write", recorder: SentRecorder, after: [ScriptStep] = [], defaults: UserDefaults = freshDefaults()
    ) throws -> TerminalSessionModel {
        let script = MacScript(
            probe: MacProbe(
                sessions: [SessionMeta(id: "s1", name: "build", status: "running", url: "https://mac.example.invalid:7444/sessions/s1")],
                desktopAlways: false),
            sessionCaps: ["s1": "CAP"],
            desktopCap: nil,
            terminal: opening + after,
            desktop: [],
            sessionInfo: ["s1": SessionInfo(id: "s1", name: "build", status: "running", hostname: "scripted", perms: perms)],
            terminalFont: nil
        )
        let backend = RecordingBackend(inner: ScriptedMacBackend(script: script), recorder: recorder)
        let route = SessionRoute(host: try MacHost("mac.example.invalid"), sessionID: "s1", sessionName: "build")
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

    private func keyBar(_ model: TerminalSessionModel) throws -> KeyBar {
        try #require(model.terminalView.inputAccessoryView as? KeyBar)
    }

    @Test func ctrlThenTypedCSendsOneFrame() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live })
        model.terminalView.press(.ctrl)
        #expect(try keyBar(model).button(for: .ctrl)?.isArmed == true)
        model.terminalView.insertText("c")
        #expect(await wait { !recorder.binaryFrames(startingWith: 0x10).isEmpty })
        try await Task.sleep(for: .milliseconds(150))
        #expect(recorder.binaryFrames(startingWith: 0x10) == [Data([0x10, 0x03])])
        #expect(try keyBar(model).button(for: .ctrl)?.isArmed == false)
        await model.stop()
    }

    @Test func escapeKeySendsOneFrame() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live })
        model.terminalView.press(.escape)
        #expect(await wait { !recorder.binaryFrames(startingWith: 0x10).isEmpty })
        try await Task.sleep(for: .milliseconds(150))
        #expect(recorder.binaryFrames(startingWith: 0x10) == [Data([0x10, 0x1B])])
        await model.stop()
    }

    @Test func readOnlyTypingSendsNothingAndShowsTheToast() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(perms: "read", recorder: recorder)
        await model.run()
        #expect(await wait { model.status == .live && model.isReadOnly })
        #expect(model.terminalView.inputAccessoryView == nil)
        #expect(model.terminalView.inputView != nil)
        model.terminalView.insertText("x")
        model.terminalView.press(.escape)
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.binaryFrames(startingWith: 0x10).isEmpty)
        #expect(model.toast == "This session is read-only.")
        await model.stop()
    }

    /// Device finding 4: SwiftTerm's accessory has a keyboard icon that opens its F-key panel instead of hiding the
    /// keyboard. Our bar replaces it and has a Hide Keyboard control.
    @Test func keyBarReplacesSwiftTermsAccessoryInTheFixedOrder() throws {
        let model = try Self.model(recorder: SentRecorder())
        let bar = try keyBar(model)
        #expect(!(model.terminalView.inputAccessoryView is TerminalAccessory))
        #expect(bar.keyButtons.compactMap(\.key) == KeyBarKey.allCases)
        #expect(bar.keyButtons.map(\.accessibilityLabel) == [
            "Escape", "Tab", "Control", "Option", "Shift", "Left Arrow", "Up Arrow", "Down Arrow", "Right Arrow", "Vertical Bar",
        ])
        #expect(bar.hideButton.accessibilityLabel == "Hide Keyboard")
        #expect(bar.frame.height == 52)
    }

    @Test func hideKeyboardResignsTheTerminal() throws {
        let model = try Self.model(recorder: SentRecorder())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.addSubview(model.container)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        #expect(model.terminalView.becomeFirstResponder())
        try keyBar(model).hideButton.sendActions(for: .touchUpInside)
        #expect(!model.terminalView.isFirstResponder)
    }

    @Test func armedModifierLookAndVoiceOver() throws {
        let model = try Self.model(recorder: SentRecorder())
        let ctrl = try #require(try keyBar(model).button(for: .ctrl))
        ctrl.sendActions(for: .touchUpInside)
        #expect(ctrl.isArmed)
        #expect(ctrl.accessibilityValue == "armed")
        #expect(ctrl.accessibilityTraits.contains(.selected))
        // The armed fill is the accent, never the white legend it carries (it drew white on white).
        let fill = try #require(ctrl.backgroundColor).resolvedColor(with: ctrl.traitCollection)
        #expect(fill != UIColor.white.resolvedColor(with: ctrl.traitCollection))
        let accent = try #require(ctrl.superview?.tintColor).resolvedColor(with: ctrl.traitCollection)
        #expect(fill == accent)
        ctrl.sendActions(for: .touchUpInside)
        #expect(!ctrl.isArmed)
        #expect(ctrl.accessibilityValue == nil)
        #expect(!ctrl.accessibilityTraits.contains(.selected))
    }

    @Test func aQuickTapShowsThePressedFillForAtLeast100ms() async throws {
        let model = try Self.model(recorder: SentRecorder())
        let esc = try #require(try keyBar(model).button(for: .escape))
        // IN-02: measure how long the fill stayed rather than sampling after a fixed sleep, which a loaded Simulator
        // overshoots past 100 ms.
        let pressed = CACurrentMediaTime()
        esc.isHighlighted = true
        esc.isHighlighted = false
        #expect(esc.showsPressed)
        #expect(await wait { !esc.showsPressed })
        #expect(CACurrentMediaTime() - pressed >= KeyButton.minimumPressedDuration)
    }

    // MARK: Plan 02-14 Task 1: paste, copy, find, Fit, font size, keyboard toggle

    private static let pasteText = String(repeating: "a", count: 40_000)

    private static func pasteSteps() -> [ScriptStep] {
        [
            .expectClient("paste 1", { $0 == .binary(Data([0x10]) + Data(repeating: 0x61, count: 32_767)) }),
            .expectClient("paste 2", { $0 == .binary(Data([0x10]) + Data(repeating: 0x61, count: 40_000 - 32_767)) }),
            .expectClient("ping", { $0 == .binary(Data([0x12])) }),
        ]
    }

    nonisolated private static func isClaim(_ message: WireMessage) -> Bool {
        guard case .binary(let data) = message else { return false }
        return data.count == 6 && data[0] == 0x11 && data[5] == 0x01
    }

    @Test func pasteGoesThroughThePastePathAndDeliveredShowsNoBanner() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder, after: Self.pasteSteps() + [.server(.binary(Data([0x04])))])
        let pasteboard = UIPasteboard.withUniqueName()
        pasteboard.string = Self.pasteText
        model.pasteboard = pasteboard
        await model.run()
        #expect(await wait { model.status == .live })
        #expect(model.canPaste)
        model.paste()
        // The ping after the frames is the paste path's acknowledgement; typed input sends none.
        #expect(await wait { !recorder.binaryFrames(startingWith: 0x12).isEmpty })
        try await Task.sleep(for: .milliseconds(300))
        #expect(recorder.binaryFrames(startingWith: 0x10).count == 2)
        #expect(!model.pasteWarning)
        #expect(model.status == .live)
        await model.stop()
    }

    @Test func pasteCutShortShowsAPersistentWarningAndIsNeverResent() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder, after: Self.pasteSteps() + [.close(code: 1006, reason: "")])
        let pasteboard = UIPasteboard.withUniqueName()
        pasteboard.string = Self.pasteText
        model.pasteboard = pasteboard
        await model.run()
        #expect(await wait { model.status == .live })
        model.paste()
        #expect(await wait { model.pasteWarning })
        // The session comes back on its own; the warning stays and nothing is sent again.
        #expect(await wait { model.status == .live })
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.pasteWarning)
        #expect(recorder.binaryFrames(startingWith: 0x10).count == 2)
        model.dismissPasteWarning()
        #expect(!model.pasteWarning)
        await model.stop()
    }

    @Test func pasteIsDisabledWhenEmptyOrReadOnlyAndAnEmptyPasteSendsNothing() async throws {
        let recorder = SentRecorder()
        let model = try Self.model(recorder: recorder)
        let pasteboard = UIPasteboard.withUniqueName()
        model.pasteboard = pasteboard
        await model.run()
        #expect(await wait { model.status == .live })
        #expect(!model.canPaste)
        model.paste()
        pasteboard.string = ""
        model.paste()
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.binaryFrames(startingWith: 0x10).isEmpty)
        pasteboard.string = "x"
        #expect(model.canPaste)
        await model.stop()

        let readOnlyRecorder = SentRecorder()
        let readOnly = try Self.model(perms: "read", recorder: readOnlyRecorder)
        let filled = UIPasteboard.withUniqueName()
        filled.string = "rm -rf /tmp/x"
        readOnly.pasteboard = filled
        await readOnly.run()
        #expect(await wait { readOnly.status == .live && readOnly.isReadOnly })
        #expect(!readOnly.canPaste)
        readOnly.paste()
        try await Task.sleep(for: .milliseconds(200))
        #expect(readOnlyRecorder.binaryFrames(startingWith: 0x10).isEmpty)
        #expect(readOnly.toast == "This session is read-only.")
        await readOnly.stop()
    }

    @Test func copyWithASelectionShowsCopiedAndWithoutOneChangesNothing() async throws {
        let model = try Self.model(recorder: SentRecorder())
        await model.run()
        #expect(await wait { model.status == .live })
        UIPasteboard.general.string = "keep"
        model.terminalView.copy(nil)
        #expect(UIPasteboard.general.string == "keep")
        #expect(model.toast == nil)

        model.terminalView.selectAll(nil)
        model.terminalView.copy(nil)
        #expect(UIPasteboard.general.string?.contains("demo$") == true)
        #expect(model.toast == "Copied")
        await model.stop()
    }

    @Test func findCountsMatchesCaseInsensitivelyAndHandlesEmptyAndZero() async throws {
        let model = try Self.model(recorder: SentRecorder())
        await model.run()
        #expect(await wait { model.status == .live })
        model.terminalView.feed(text: "\r\nfoo one\r\nFOO two\r\nbar foo\r\n")
        let find = FindController(terminalView: model.terminalView)
        #expect(find.countText == nil)
        #expect(!find.canStep)

        find.query = "foo"
        #expect(await wait { find.total == 3 })
        #expect(find.canStep)
        let first = find.index
        #expect((1...3).contains(first))
        #expect(find.countText == "\(first) of 3")
        find.next()
        #expect(find.index != first)
        #expect(find.countText == "\(find.index) of 3")
        find.previous()
        #expect(find.index == first)

        find.query = "zzz"
        #expect(find.countText == "No matches")
        #expect(!find.canStep)

        find.query = ""
        #expect(find.countText == nil)
        #expect(!find.canStep)
        find.close()
        #expect(!model.terminalView.highlightsAllSearchMatches)
        await model.stop()
    }

    @Test func findShows999PlusAboveTheLimit() async throws {
        let model = try Self.model(recorder: SentRecorder())
        await model.run()
        #expect(await wait { model.status == .live })
        model.terminalView.feed(text: String(repeating: "\r\nmatch", count: 1_200))
        let find = FindController(terminalView: model.terminalView)
        find.query = "match"
        #expect(await wait { find.total >= 1_000 })
        #expect(find.countText?.hasSuffix("999+") == true)
        #expect(model.terminalView.highlightsAllSearchMatches)
        find.close()
        await model.stop()
    }

    @Test func fitToScreenClaimsOnceAndFontSizeNeverClaims() async throws {
        let recorder = SentRecorder()
        let defaults = Self.freshDefaults()
        let model = try Self.model(recorder: recorder, after: [.expectClient("claim", Self.isClaim)], defaults: defaults)
        await model.run()
        #expect(await wait { model.status == .live })
        model.container.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        model.container.layoutIfNeeded()

        model.adjustFontSize(1)
        #expect(model.fontSize == 15)
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == 15)
        model.adjustFontSize(-2)
        #expect(model.fontSize == 13)
        model.resetFontSize()
        #expect(model.fontSize == FitMaths.defaultFontSize)
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.binaryFrames(startingWith: 0x11).isEmpty)

        model.fitToScreen()
        let viewport = model.container.viewportSize
        let fit = FitMaths.fit(viewportWidth: viewport.width, viewportHeight: viewport.height, cell: model.container.cellSize)
        #expect(await wait { recorder.binaryFrames(startingWith: 0x11).count == 1 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.binaryFrames(startingWith: 0x11) == [ClientFrame.claimResize(cols: UInt16(fit.cols), rows: UInt16(fit.rows))])
        await model.stop()
    }

    /// Debug terminal-resign-hang: SwiftUI was handed the container itself and re-parented it while the old screen still
    /// showed it, so the focused terminal resigned inside SwiftUI's update and the app hung. A slot moves nothing when
    /// made, takes the container in its own window without a resign, and from another window only after a main-queue turn.
    @Test func terminalSlotTakesTheContainerOnlyOnScreen() async throws {
        let model = try Self.model(recorder: SentRecorder())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let first = TerminalSlot(container: model.container)
        #expect(model.container.superview == nil)
        window.addSubview(first)
        #expect(model.container.superview === first)
        #expect(model.terminalView.becomeFirstResponder())

        let second = TerminalSlot(container: model.container)
        #expect(model.container.superview === first)
        window.addSubview(second)
        #expect(model.container.superview === second)
        #expect(model.terminalView.isFirstResponder)

        let other = UIWindow(windowScene: scene)
        defer { other.isHidden = true }
        let third = TerminalSlot(container: model.container)
        other.addSubview(third)
        #expect(model.container.superview === second)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(model.container.superview === third)
    }

    @Test func keyboardToggleShowsAndHidesTheKeyboard() throws {
        let model = try Self.model(recorder: SentRecorder())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.addSubview(model.container)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        #expect(!model.keyboardShown)
        model.toggleKeyboard()
        #expect(model.terminalView.isFirstResponder)
        #expect(model.keyboardShown)
        model.toggleKeyboard()
        #expect(!model.terminalView.isFirstResponder)
        #expect(!model.keyboardShown)
    }

    // MARK: Plan 02-14 Task 2: pan per the device result, pinch guard, tap feedback, Jump to Bottom

    /// Device finding 1: a two-finger drag also ran the pinch recognizer, and its end claimed the Mac grid with the
    /// font size unchanged. A gesture whose scale stays near 1 must send no claim and store no size; a real pinch still
    /// claims once.
    @Test func aTwoFingerPanWithScaleNearOneNeverClaimsButARealPinchDoes() async throws {
        let recorder = SentRecorder()
        let defaults = Self.freshDefaults()
        let model = try Self.model(recorder: recorder, after: [.expectClient("claim", Self.isClaim)], defaults: defaults)
        await model.run()
        #expect(await wait { model.status == .live })
        let container = model.container
        container.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        container.layoutIfNeeded()

        container.handlePinch(.began, scale: 1)
        container.handlePinch(.changed, scale: 1.02)
        // No live zoom or HUD while the scale has not reached another whole point.
        #expect(model.terminalView.transform == .identity)
        #expect(model.pinchHUD == nil)
        container.handlePinch(.ended, scale: 1.02)
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.binaryFrames(startingWith: 0x11).isEmpty)
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == nil)
        #expect(model.fontSize == FitMaths.defaultFontSize)
        #expect(model.pinchHUD == nil)

        // WR-02: a 4 % spread at 14 pt rounds to 15 pt but is still a pan, not a zoom.
        container.handlePinch(.began, scale: 1)
        container.handlePinch(.changed, scale: 1.04)
        #expect(model.terminalView.transform == .identity)
        #expect(model.pinchHUD == nil)
        container.handlePinch(.ended, scale: 1.04)
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.binaryFrames(startingWith: 0x11).isEmpty)
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == nil)

        container.handlePinch(.began, scale: 1)
        container.handlePinch(.changed, scale: 1.5)
        #expect(model.pinchHUD == "21 pt")
        container.handlePinch(.ended, scale: 1.5)
        #expect(await wait { recorder.binaryFrames(startingWith: 0x11).count == 1 })
        #expect(TerminalFontSize.deviceSize(defaults: defaults) == 21)
        #expect(model.terminalView.transform == .identity)
        await model.stop()
    }

    /// Device finding 2: two fingers pan both axes. SwiftTerm's own scroll pan keeps one finger only, so a two-finger
    /// drag reaches the container's pan instead of scrolling the scrollback vertically.
    @Test func twoFingersPanBothAxesAndBelongToTheContainer() async throws {
        let model = try Self.model(recorder: SentRecorder())
        await model.run()
        #expect(await wait { model.status == .live })
        #expect(model.terminalView.panGestureRecognizer.maximumNumberOfTouches == 1)
        let container = model.container
        container.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        container.layoutIfNeeded()
        let size = model.terminalView.bounds.size
        #expect(size.width > 300 && size.height > 200)
        container.contentOffset.x = 0
        let top = model.terminalView.frame.minY

        container.panByTwoFingers(CGPoint(x: -100, y: 40))
        #expect(container.contentOffset.x == 100)
        #expect(model.terminalView.frame.minY == min(0, top + 40))
        #expect(!container.autoFollow)
    }

    /// Device finding 3 and A7 (no on both devices): inside a mouse-reporting program the one-finger sideways pan is
    /// off, so one-finger drags reach the program, and the two-finger pan is the sideways pan.
    @Test func mouseReportingTurnsOffTheOneFingerSidewaysPan() async throws {
        let model = try Self.model(recorder: SentRecorder())
        let container = model.container
        #expect(container.panGestureRecognizer.isEnabled)
        model.terminalView.feed(text: "\u{1B}[?1000h\u{1B}[?1006h")
        #expect(await wait { container.mouseReportingActive })
        #expect(!container.panGestureRecognizer.isEnabled)
        #expect(model.terminalView.panGestureRecognizer.maximumNumberOfTouches == 1)
        model.terminalView.feed(text: "\u{1B}[?1000l\u{1B}[?1006l")
        #expect(await wait { !container.mouseReportingActive })
        #expect(container.panGestureRecognizer.isEnabled)
    }

    @Test func aTapInAMouseReportingProgramShowsABriefHighlight() async throws {
        let model = try Self.model(recorder: SentRecorder())
        let container = model.container
        container.showTapFeedback(at: CGPoint(x: 50, y: 60))
        #expect(container.tapHighlight == nil)

        container.mouseReportingActive = true
        container.showTapFeedback(at: CGPoint(x: 50, y: 60))
        let highlight = try #require(container.tapHighlight)
        #expect(highlight.superview === container)
        #expect(highlight.bounds.size == CGSize(width: 32, height: 32))
        #expect(highlight.center == CGPoint(x: 50, y: 60))
        #expect(!highlight.isUserInteractionEnabled)
        // Held at least 150 ms; the upper bound is loose because parallel hosted tests share the main actor.
        try await Task.sleep(for: .milliseconds(100))
        #expect(highlight.superview === container)
        #expect(await wait { highlight.superview == nil })
    }

    /// F3, with scrollback as in a live session: the view shows the lowest rows that hold the cursor and column 0
    /// when the cursor fits; a scroll back or a two-finger pan holds it until Jump to Bottom or typing.
    @Test func theViewFollowsTheCursorDownAndLeftWithScrollback() async throws {
        let model = try Self.model(recorder: SentRecorder())
        await model.run()
        #expect(await wait { model.status == .live && model.hostGrid != nil })
        // From here on nothing awaits, so the scripted relay (which never answers pings) cannot reset the emulator
        // in the middle; output goes through the model's own path and one layout pass, as on the device.
        let container = model.container
        let terminal = model.terminalView
        container.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        container.layoutIfNeeded()
        let cell = container.cellSize
        // The 80 x 24 grid is wider and taller than the view; `bottom` puts its last row at the view's bottom edge.
        let bottom = 200 - 24 * cell.height
        #expect(bottom < 0 && terminal.bounds.width > 300)
        func output(_ text: String) {
            model.handle(.output(Data(text.utf8)))
            container.layoutIfNeeded()
        }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.5 }
        func cursor() -> Position { terminal.terminalStateSnapshot().cursor }

        // 200 lines of scrollback, then a long line on the last row: the view is at the bottom and scrolled right.
        output((1...200).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n" + String(repeating: "x", count: 70))
        #expect(terminal.canScroll && cursor().col == 70)
        #expect(container.contentOffset.x > 0 && near(terminal.frame.minY, bottom))
        // A short prompt after it: back to column 0 (the iPad half of F3).
        output("\r\n$ ")
        #expect(cursor().col == 2 && container.contentOffset.x == 0 && near(terminal.frame.minY, bottom))
        // A clear that keeps the scrollback (no ED3) and five lines: the grid's top (the iPhone half of F3), with the
        // live screen on display.
        output("\u{1B}[H\u{1B}[2J" + (1...5).map { "out \($0)" }.joined(separator: "\r\n") + "\r\n$ ")
        #expect(cursor().row == 5 && 6 * cell.height < 200)
        #expect(near(terminal.frame.minY, 0))
        #expect(terminal.canScroll && terminal.scrollPosition == 1)
        #expect(terminal.visibleRowsText(0..<1).first?.hasPrefix("out 1") == true)
        // Output down to row 15: that row at the view's bottom edge.
        output(String(repeating: "\r\nmore", count: 10))
        #expect(cursor().row == 15 && near(terminal.frame.minY, 200 - 16 * cell.height))

        // Scrolled back into the scrollback: output does not move the view; Jump to Bottom follows again.
        terminal.scroll(toPosition: 0)
        let held = terminal.frame.minY
        output(String(repeating: "\r\nmore", count: 20))
        #expect(cursor().row == 23 && terminal.scrollPosition == 0)
        #expect(terminal.frame.minY == held)
        model.jumpToBottom()
        container.layoutIfNeeded()
        #expect(terminal.scrollPosition == 1 && near(terminal.frame.minY, bottom))

        // A two-finger pan holds through output too, until typing.
        container.panByTwoFingers(CGPoint(x: -50, y: 60))
        let panned = (y: terminal.frame.minY, x: container.contentOffset.x)
        #expect(panned.x == 50 && near(panned.y, bottom + 60))
        output("\r\nmore")
        #expect(cursor().col == 4 && terminal.frame.minY == panned.y && container.contentOffset.x == panned.x)
        model.send(source: terminal, data: [0x61])
        container.layoutIfNeeded()
        #expect(near(terminal.frame.minY, bottom) && container.contentOffset.x == 0)
        await model.stop()
    }

    /// F3: after `clear` trimmed the scrollback (ED3), SwiftTerm kept its scroll offset rows past the screen, so the
    /// shell view drew blank (reproduced in the Simulator with seq, a pause, then ED2 and ED3 alone). The next layout
    /// pass puts the offset back on the screen's rows. Outside a window SwiftTerm never moves the offset itself, so
    /// the test sets the stale offset it left behind.
    @Test func aStaleTerminalScrollOffsetAfterClearIsPutBack() async throws {
        let model = try Self.model(recorder: SentRecorder())
        await model.run()
        #expect(await wait { model.status == .live && model.hostGrid != nil })
        let container = model.container
        let terminal = model.terminalView
        container.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        container.layoutIfNeeded()
        let cell = container.cellSize.height
        terminal.contentSize.height = 101 * cell
        terminal.contentOffset.y = 51 * cell - 1
        model.handle(.output(Data("\u{1B}[H\u{1B}[2J\u{1B}[3Jafter-ed3\r\n$ ".utf8)))
        container.layoutIfNeeded()
        #expect(terminal.terminalStateSnapshot().viewportRow == 0)
        #expect(terminal.contentOffset.y == 0)
        await model.stop()
    }

    @Test func jumpToBottomShowsWhenScrolledBackAndReturnsToLiveOutput() async throws {
        let model = try Self.model(recorder: SentRecorder())
        await model.run()
        #expect(await wait { model.status == .live })
        let terminal = model.terminalView
        // No scrollback yet: position 0 means nothing to jump to.
        model.scrolled(source: terminal, position: 0)
        #expect(!model.showsJumpToBottom)

        terminal.feed(text: String(repeating: "line\r\n", count: 200))
        #expect(await wait { terminal.canScroll })
        terminal.scroll(toPosition: 0)
        model.scrolled(source: terminal, position: terminal.scrollPosition)
        #expect(model.showsJumpToBottom)

        model.jumpToBottom()
        #expect(terminal.scrollPosition == 1)
        #expect(!model.showsJumpToBottom)
        await model.stop()
    }
}
