import Foundation
import OSLog
import PorttyKit
import SwiftUI
import Testing
@testable import Portty

/// The native half of Unlock This Mac (DESK-10, SEC-02): the lock card, the sheet's once-per-episode presentation, the
/// one unlock command and the unlocked toasts. The page half (0x01 + UTF-8 on the data channel, zeroed bytes) is
/// DesktopViewer unlock.test.ts. The password is an obviously fake value; no expectation prints it, so every check that
/// involves it is reduced to a Bool first.
@MainActor
@Suite("DesktopUnlockTests")
struct DesktopUnlockTests {
    static let fake = "fake-pw-0451-not-real"

    final class Posted {
        var all: [[String: Any]] = []
        var raw: [String] = []
        var unlocks: [[String: Any]] { all.filter { $0["c"] as? String == "unlock" } }
    }

    private static func event(_ e: String, _ d: String) -> String { #"{"v":1,"t":"event","e":"\#(e)","d":\#(d)}"# }
    private static func rights(unlock: Bool) -> String {
        event("rights", #"{"control":true,"clipboard":true,"surface":true,"unlock":\#(unlock),"audio":false}"#)
    }
    private static func state(_ s: String, locked: Bool) -> String { event("state", #"{"s":"\#(s)","locked":\#(locked)}"#) }
    private static func unlock(_ d: String) -> String { event("unlock", d) }
    private static let streaming = event("status", #"{"s":"streaming"}"#)

    /// A streaming model whose hello granted (or not) the unlock right, with its posts recorded.
    private static func model(unlock: Bool = true) async throws -> (DesktopSessionModel, Posted) {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-u15",
            terminal: [], desktop: [], desktopOpenFailures: []))
        let name = "DesktopUnlockTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let model = DesktopSessionModel(
            host: try MacHost("mac.example.invalid"), backend: backend, touchStore: DesktopTouchModeStore(defaults: defaults))
        let posted = Posted()
        model.post = { text in
            posted.raw.append(text)
            if let fields = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                posted.all.append(fields)
            }
        }
        _ = await model.handle(streaming)
        _ = await model.handle(rights(unlock: unlock))
        return (model, posted)
    }

    private static func present(_ model: DesktopSessionModel) -> DesktopPresentation {
        .make(status: model.status, hasPicture: model.hasPicture, stillTrying: false, backOnline: false, macName: "studio",
              macState: model.macState, viewOnly: model.mode == .view, locked: model.isLocked, canUnlock: model.canUnlock)
    }

    private func wait(_ timeout: Duration = .seconds(5), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    // MARK: Lock card

    @Test func lockedWithTheUnlockRightShowsTheCardWithItsButton() async throws {
        let (model, _) = try await Self.model(unlock: true)
        _ = await model.handle(Self.state("locked", locked: true))
        let shown = Self.present(model)
        #expect(shown.lockCard == .unlockHere)
        #expect(shown.statusWord == "Locked")
        #expect(shown.dotRole == .attention)
    }

    @Test func withoutTheUnlockRightTheCardIsTextOnlyAndNoSheetComes() async throws {
        let (model, _) = try await Self.model(unlock: false)
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(Self.present(model).lockCard == .atMac)
        #expect(!model.showingUnlock)
    }

    /// The locked flag on a streaming state counts, as the Mac viewer reads it; View Only is appended after Locked.
    @Test func theLockedFlagAloneLocksAndViewOnlyFollowsLocked() async throws {
        let (model, _) = try await Self.model()
        model.setMode(.view)
        _ = await model.handle(Self.state("streaming", locked: true))
        #expect(model.isLocked)
        #expect(Self.present(model).statusWord == "Locked · View Only")
        #expect(Self.present(model).lockCard == .unlockHere)
    }

    @Test func anotherStageCardOrUnlockedHidesTheLockCard() async throws {
        let (model, _) = try await Self.model()
        _ = await model.handle(Self.state("display_asleep", locked: true))
        #expect(Self.present(model).lockCard == nil)
        _ = await model.handle(Self.state("streaming", locked: false))
        #expect(Self.present(model).lockCard == nil)
        #expect(!model.isLocked)
    }

    // MARK: The one send

    @Test func submittingSendsExactlyOneUnlockCommandCarryingThePassword() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        posted.all.removeAll()
        model.sendUnlock(Self.fake)
        #expect(posted.all.count == 1)
        #expect(posted.unlocks.count == 1)
        let carried = posted.unlocks.first?["password"] as? String == Self.fake
        #expect(carried)
        #expect(model.unlockSentAt != nil)
    }

    @Test func noSendWithoutTheRightWhenUnlockedOrWhileReconnecting() async throws {
        let (noRight, noRightPosted) = try await Self.model(unlock: false)
        _ = await noRight.handle(Self.state("locked", locked: true))
        noRight.sendUnlock(Self.fake)
        #expect(noRightPosted.unlocks.isEmpty)

        let (model, posted) = try await Self.model()
        model.sendUnlock(Self.fake)
        model.sendUnlock("")
        #expect(posted.unlocks.isEmpty)
        _ = await model.handle(Self.state("locked", locked: true))
        _ = await model.handle(Self.event("status", #"{"s":"reconnecting"}"#))
        model.sendUnlock(Self.fake)
        #expect(posted.unlocks.isEmpty)
    }

    /// No stored property of the model holds the password after the send (T-03-28).
    @Test func theModelKeepsNoCopyOfThePassword() async throws {
        let (model, _) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        model.sendUnlock(Self.fake)
        _ = await model.handle(Self.unlock(#"{"state":"failed","failures":1,"waitMs":0,"reason":"","byPortty":false}"#))
        let held = Mirror(reflecting: model).children.contains { String(describing: $0.value).contains(Self.fake) }
        #expect(!held)
    }

    /// SEC-02: the planted password goes through the send and through two rejected bridge messages (both logged at error
    /// level), then the app's own unified-log entries are searched for it. A marker logged here proves the read-back works
    /// in this run (logd may drop a busy process's repeats; info-level entries are not stored on the Simulator, WINDOWS #10).
    @Test func thePlantedPasswordNeverReachesTheLog() async throws {
        // Whole seconds: stored entry dates can read back earlier than a sub-second start.
        let start = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 1)
        let (model, _) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        model.sendUnlock(Self.fake)
        _ = await model.handle(#"{"v":1,"t":"nope","password":"\#(Self.fake)"}"#)
        _ = await model.handle(Self.event("unlock", #"{"state":"\#(Self.fake)"}"#))
        let scan = try await Self.scanLog(since: start)
        #expect(scan.sawMarker, "the marker was not read back: the scan proves nothing")
        #expect(!scan.leaked)
    }

    /// DESK-10, SEC-02, D-21, D-23: after a real send through the web host (the model posting into the loaded page) and
    /// the Mac's answer, no String reachable by reflection from the model, its relay or the web host holds the password,
    /// and this process's unified log holds it nowhere.
    @Test func passwordLeavesNoResidue() async throws {
        let start = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) - 1)
        let (model, _) = try await Self.model()
        let host = ViewerWebHost(model: model)
        let window = try DesktopSliceTests.show(host)
        #expect(await wait(.seconds(10)) { !host.webView.isLoading })
        // The loaded page may have reset the state; set it again with no suspension before the send.
        _ = await model.handle(Self.streaming)
        _ = await model.handle(Self.rights(unlock: true))
        _ = await model.handle(Self.state("locked", locked: true))
        model.sendUnlock(Self.fake)
        let sent = model.unlockSentAt != nil
        #expect(sent, "the unlock was not sent: the residue check proves nothing")
        _ = await model.handle(Self.unlock(#"{"state":"failed","failures":1,"waitMs":0,"reason":"","byPortty":false}"#))
        try await Task.sleep(for: .milliseconds(300))

        let held = Self.reaches(Self.fake, from: model) || Self.reaches(Self.fake, from: host)
        #expect(!held)
        let scan = try await Self.scanLog(since: start)
        #expect(scan.scanned > 0)
        #expect(scan.sawMarker, "the marker was not read back: the scan proves nothing")
        #expect(!scan.leaked)

        host.tearDown()
        window.isHidden = true
        await model.stop()
    }

    /// True if any String or Data reachable through stored properties (Mirror; each object once, superclasses too)
    /// contains `planted`. The relay is reached through the model's own stored property.
    private static func reaches(_ planted: String, from root: Any) -> Bool {
        var seen = Set<ObjectIdentifier>()
        func walk(_ value: Any, depth: Int) -> Bool {
            if let text = value as? String { return text.contains(planted) }
            if let text = value as? Substring { return text.contains(planted) }
            if let data = value as? Data { return data.range(of: Data(planted.utf8)) != nil }
            let mirror = Mirror(reflecting: value)
            guard depth < 16 else { return false }
            if mirror.displayStyle == .class, !seen.insert(ObjectIdentifier(value as AnyObject)).inserted { return false }
            var level: Mirror? = mirror
            while let current = level {
                if current.children.contains(where: { walk($0.value, depth: depth + 1) }) { return true }
                level = current.superclassMirror
            }
            return false
        }
        return walk(root, depth: 0)
    }

    /// Logs a marker last (once it reads back, the entries before it are stored too; busy runs store late, so this
    /// polls), then searches this process's app.portty.mobile entries since `start` for the fake password.
    private static func scanLog(since start: Date) async throws -> (scanned: Int, sawMarker: Bool, leaked: Bool) {
        let marker = "unlock-scan-\(UUID().uuidString)"
        Logger(subsystem: "app.portty.mobile", category: "test").error("\(marker, privacy: .public)")
        var result = (scanned: 0, sawMarker: false, leaked: false)
        let deadline = ContinuousClock.now + .seconds(15)
        while !result.sawMarker, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(500))
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries(
                at: store.position(date: start), matching: NSPredicate(format: "subsystem == %@", "app.portty.mobile"))
            result = (0, false, false)
            for case let entry as OSLogEntryLog in entries where entry.date >= start {
                result.scanned += 1
                if entry.composedMessage.contains(marker) { result.sawMarker = true }
                if entry.composedMessage.contains(fake) || entry.composedMessage.contains("fake-pw") { result.leaked = true }
            }
        }
        return result
    }

    // MARK: Privacy cover (D-22, U-07: the app-switcher snapshot; the snapshot itself is a device row in 03-18)

    @Test func theCoverShowsOnlyWithTheSheetUpAndTheSceneNotActive() {
        #expect(DesktopPrivacyCover.shows(unlockSheet: true, phase: .inactive))
        #expect(DesktopPrivacyCover.shows(unlockSheet: true, phase: .background))
        #expect(!DesktopPrivacyCover.shows(unlockSheet: true, phase: .active))
        // O-1 default: the desktop alone is never covered.
        for phase in [ScenePhase.active, .inactive, .background] {
            #expect(!DesktopPrivacyCover.shows(unlockSheet: false, phase: phase))
        }
    }

    /// The cover is its own window above alerts (so above the presented sheet and the video layer): opaque system
    /// background, a lock glyph and no text; raised once per scene and released when hidden.
    @Test func theCoverIsAnOpaqueLockWindowAboveAlertsAndIsReleased() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let cover = DesktopPrivacyCover.Cover()
        cover.set(true, in: scene)
        let window = try #require(cover.window)
        #expect(!window.isHidden)
        #expect(window.windowScene === scene)
        #expect(window.windowLevel > .alert)
        let root = try #require(window.rootViewController?.view)
        #expect(root.backgroundColor == .systemBackground)
        let images = root.subviews.compactMap { $0 as? UIImageView }
        #expect(images.count == 1)
        #expect(images.first?.image?.isSymbolImage == true)
        #expect(images.first?.tintColor == .secondaryLabel)
        #expect(!root.subviews.contains { $0 is UILabel })

        cover.set(true, in: scene)
        #expect(cover.window === window)
        cover.set(false, in: scene)
        #expect(cover.window == nil)
        #expect(window.isHidden)
    }

    @Observable final class CoverFlags {
        var shown = false
        var present = true
    }

    /// The cover as DesktopScreen places it: an invisible background view that finds its own window scene.
    private struct CoverHarness: View {
        let flags: CoverFlags
        var body: some View {
            if flags.present { Color.clear.background(DesktopPrivacyCover(shown: flags.shown)) }
        }
    }

    @Test func theBackgroundViewRaisesTheCoverInItsSceneAndReleasesItWhenGone() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let covers = { scene.windows.filter { $0.windowLevel == .alert + 1 && !$0.isHidden } }
        let flags = CoverFlags()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: CoverHarness(flags: flags))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        try await Task.sleep(for: .milliseconds(100))
        #expect(covers().isEmpty)
        flags.shown = true
        #expect(await wait { covers().count == 1 })
        flags.shown = false
        #expect(await wait { covers().isEmpty })
        flags.shown = true
        #expect(await wait { covers().count == 1 })
        // The screen going away releases it (dismantle).
        flags.present = false
        #expect(await wait { covers().isEmpty })
    }

    @Observable final class Phase {
        var value = ScenePhase.active
    }

    /// The real sheet in a real window, with the scene phase injected: what a person sees in the field.
    private struct SheetHarness: View {
        let model: DesktopSessionModel
        let phase: Phase
        var body: some View {
            if model.showingUnlock { DesktopUnlockSheet(model: model).environment(\.scenePhase, phase.value) }
        }
    }

    private static func showSheet(_ model: DesktopSessionModel, _ phase: Phase) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: SheetHarness(model: model, phase: phase))
        window.makeKeyAndVisible()
        return window
    }

    private static func field(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        for sub in view.subviews { if let field = field(in: sub) { return field } }
        return nil
    }

    /// Finds the sheet's field and types the fake password into it.
    private func typeFake(in window: UIWindow) async throws -> UITextField {
        #expect(await wait { Self.field(in: window) != nil })
        let field = try #require(Self.field(in: window))
        #expect(field.isSecureTextEntry)
        _ = field.becomeFirstResponder()
        field.insertText(Self.fake)
        let typed = field.text == Self.fake
        #expect(typed)
        return field
    }

    private func fieldIsEmpty(_ window: UIWindow) async -> Bool {
        await wait { Self.field(in: window)?.text?.isEmpty == true }
    }

    @Test func theFieldEmptiesWhenTheSceneGoesInactiveOrToTheBackground() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        let phase = Phase()
        let window = try Self.showSheet(model, phase)
        defer { window.isHidden = true }

        _ = try await typeFake(in: window)
        phase.value = .inactive
        #expect(await fieldIsEmpty(window))

        phase.value = .active
        _ = try await typeFake(in: window)
        phase.value = .background
        #expect(await fieldIsEmpty(window))
        #expect(posted.unlocks.isEmpty)
    }

    @Test func submitSendsOnceAndEmptiesTheField() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        let window = try Self.showSheet(model, Phase())
        defer { window.isHidden = true }

        let field = try await typeFake(in: window)
        field.insertText("\n")  // what the keyboard's Return key sends
        #expect(await fieldIsEmpty(window))
        #expect(posted.unlocks.count == 1)
        let carried = posted.unlocks.first?["password"] as? String == Self.fake
        #expect(carried)
    }

    /// Don't Unlock and a swipe down both only set showingUnlock false; the field is empty when the sheet comes back.
    @Test func closingTheSheetLeavesAnEmptyFieldNextTime() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        let window = try Self.showSheet(model, Phase())
        defer { window.isHidden = true }

        _ = try await typeFake(in: window)
        model.showingUnlock = false
        #expect(await wait { Self.field(in: window) == nil })
        model.showingUnlock = true
        #expect(await wait { Self.field(in: window) != nil })
        #expect(await fieldIsEmpty(window))
        #expect(posted.unlocks.isEmpty)
    }

    // MARK: Status lines (the rules themselves are PorttyKit UnlockPresentationTests)

    @Test func theSheetLineFollowsTheMacAndTheConnection() async throws {
        let (model, _) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(model.unlockLine(at: .now).kind == .help)
        model.sendUnlock(Self.fake)
        #expect(model.unlockLine(at: .now).kind == .unlocking)
        #expect(model.unlockLine(at: .now + .seconds(8)).kind == .couldNotRun)
        _ = await model.handle(Self.unlock(#"{"state":"failed","failures":2,"waitMs":0,"reason":"","byPortty":false}"#))
        let wrong = model.unlockLine(at: .now)
        #expect(wrong.kind == .wrong)
        #expect(wrong.detail == "If the next try fails, Unlock pauses for 15 minutes.")
        _ = await model.handle(Self.event("status", #"{"s":"reconnecting"}"#))
        #expect(model.unlockLine(at: .now).text == "Reconnecting...")
        #expect(model.unlockLine(at: .now).blocksUnlock)
    }

    /// After a background the sheet stays up, but nothing can be sent until the new connection says the Mac is locked,
    /// and what the Mac said before is gone (WR-06).
    @Test func afterABackgroundTheSheetWaitsForTheMacBeforeItSends() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(model.sendUnlock(Self.fake))
        _ = await model.handle(Self.unlock(#"{"state":"rate_limited","failures":1,"waitMs":3000,"reason":"","byPortty":false}"#))
        model.scene(.background)
        model.scene(.active)
        let waiting = model.unlockLine(at: .now)
        #expect(waiting.kind == .reconnecting)
        #expect(waiting.blocksUnlock)
        #expect(model.unlockStatus == nil)
        #expect(model.unlockSentAt == nil)
        #expect(!model.sendUnlock(Self.fake))
        #expect(posted.unlocks.count == 1)
        _ = await model.handle(Self.streaming)
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(model.unlockLine(at: .now).kind == .help)
        #expect(model.sendUnlock(Self.fake))
        #expect(posted.unlocks.count == 2)
    }

    @Test func aRefusedSubmitKeepsTheTypedPassword() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        let window = try Self.showSheet(model, Phase())
        defer { window.isHidden = true }
        let field = try await typeFake(in: window)
        // The model's scene changes; the sheet's own phase stays active, so the sheet does not clear the field itself.
        model.scene(.background)
        model.scene(.active)
        try await Task.sleep(for: .milliseconds(100))
        field.insertText("\n")
        try await Task.sleep(for: .milliseconds(100))
        let kept = Self.field(in: window)?.text == Self.fake
        #expect(kept)
        #expect(posted.unlocks.isEmpty)
    }

    /// VoiceOver hears real lock edges only; a local reset of isLocked says nothing (IN-06).
    @Test func onlyRealLockChangesAreAnnounced() async throws {
        let (model, _) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        let locked = try #require(model.lockAnnouncement)
        #expect(locked.text == "Mac locked")
        model.scene(.background)
        model.scene(.active)
        #expect(model.lockAnnouncement == locked)
        // A reconnect to a Mac that is still locked.
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(model.lockAnnouncement == locked)
        _ = await model.handle(Self.state("streaming", locked: false))
        let unlocked = try #require(model.lockAnnouncement)
        #expect(unlocked.text == "Mac unlocked")
        #expect(unlocked.id != locked.id)
        _ = await model.handle(Self.state("locked", locked: true))
        let again = try #require(model.lockAnnouncement)
        #expect(again.text == "Mac locked")
        _ = await model.handle(Self.event("status", #"{"s":"desktop_off"}"#))
        model.tryAgain()
        #expect(model.lockAnnouncement == again)
    }

    /// The model re-checks the sheet's rule: a countdown or the pause sends nothing, whatever the button did.
    @Test func aCountdownOrThePauseRefusesTheSend() async throws {
        let (model, posted) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        _ = await model.handle(Self.unlock(#"{"state":"rate_limited","failures":1,"waitMs":3000,"reason":"","byPortty":false}"#))
        model.sendUnlock(Self.fake)
        _ = await model.handle(Self.unlock(#"{"state":"paused","failures":3,"waitMs":900000,"reason":"","byPortty":false}"#))
        model.sendUnlock(Self.fake)
        #expect(posted.unlocks.isEmpty)
    }

    // MARK: Presentation and unlock

    @Test func sheetAutoPresentsOncePerLockEpisode() async throws {
        let (model, _) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(model.showingUnlock)

        // Dismissed, then a reconnect and another locked state in the same episode: nothing presents.
        model.showingUnlock = false
        _ = await model.handle(Self.event("status", #"{"s":"reconnecting"}"#))
        _ = await model.handle(Self.streaming)
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(!model.showingUnlock)
        // The background drops the state; the resumed connection is still the same episode.
        model.scene(.background)
        model.scene(.active)
        _ = await model.handle(Self.streaming)
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(!model.showingUnlock)

        // The lock card's button still opens it.
        model.showingUnlock = true
        #expect(model.showingUnlock)

        // The Mac reports unlocked: the episode ends and the sheet goes; the next lock presents it again.
        _ = await model.handle(Self.state("streaming", locked: false))
        #expect(!model.showingUnlock)
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(model.showingUnlock)
    }

    /// The hello's rights can come after the first locked state: the sheet still presents once.
    @Test func rightsAfterTheLockStillPresentOnce() async throws {
        let (model, _) = try await Self.model(unlock: false)
        _ = await model.handle(Self.state("locked", locked: true))
        #expect(!model.showingUnlock)
        _ = await model.handle(Self.rights(unlock: true))
        #expect(model.showingUnlock)
        model.showingUnlock = false
        _ = await model.handle(Self.rights(unlock: true))
        #expect(!model.showingUnlock)
    }

    @Test func unlockedByPorttyDismissesTheSheetAndShowsTheLongToast() async throws {
        let (model, _) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        model.sendUnlock(Self.fake)
        _ = await model.handle(Self.unlock(#"{"state":"unlocking","failures":0,"waitMs":0,"reason":"","byPortty":false}"#))
        _ = await model.handle(Self.unlock(#"{"state":"unlocked","failures":0,"waitMs":0,"reason":"","byPortty":true}"#))
        _ = await model.handle(Self.state("streaming", locked: false))
        #expect(!model.showingUnlock)
        #expect(Self.present(model).lockCard == nil)
        #expect(model.toast?.text == "Mac unlocked. It locks again after you disconnect.")
        #expect(model.toast?.seconds == 5)
        #expect(model.unlockStatus == nil)
    }

    /// The by_portty message may follow the flip; it is waited for briefly.
    @Test func aByPorttyMessageJustAfterTheFlipStillSaysPorttyUnlockedIt() async throws {
        let (model, _) = try await Self.model()
        model.unlockFlipWait = .seconds(5)
        _ = await model.handle(Self.state("locked", locked: true))
        _ = await model.handle(Self.state("streaming", locked: false))
        #expect(model.toast == nil)
        _ = await model.handle(Self.unlock(#"{"state":"unlocked","failures":0,"waitMs":0,"reason":"","byPortty":true}"#))
        #expect(model.toast?.text == "Mac unlocked. It locks again after you disconnect.")
    }

    @Test func unlockedAtTheMacShowsTheShortToast() async throws {
        let (model, _) = try await Self.model()
        model.unlockFlipWait = .milliseconds(20)
        _ = await model.handle(Self.state("locked", locked: true))
        _ = await model.handle(Self.state("idle", locked: false))
        #expect(await wait { model.toast != nil })
        #expect(model.toast?.text == "Mac unlocked")
        #expect(model.toast?.seconds == 3)
    }

    @Test func aFinalStateClosesTheSheetAndAnswersEndTheWait() async throws {
        let (model, _) = try await Self.model()
        _ = await model.handle(Self.state("locked", locked: true))
        model.sendUnlock(Self.fake)
        _ = await model.handle(Self.unlock(#"{"state":"failed","failures":1,"waitMs":0,"reason":"","byPortty":false}"#))
        #expect(model.unlockSentAt == nil)
        #expect(model.unlockStatus?.state == .failed)
        _ = await model.handle(Self.event("status", #"{"s":"desktop_off"}"#))
        #expect(!model.showingUnlock)
    }
}
