import Foundation
import PorttyKit
import Synchronization
import SwiftUI
import Testing
import UIKit
@testable import Portty

/// Plan 06-04 (CONTEXT D-08, D-17): closing or opening the Duo is a compact/regular swap of the same window, or a
/// posture change that moves only frames. Either keeps the session, its one connection and its keyboard state.
/// Serialized: the windows share the host app's scene and SceneRegistry.
@MainActor
@Suite("DuoContinuityTests", .serialized)
struct DuoContinuityTests {
    private static let host = try! MacHost("mac.example.invalid")
    private static let ref = SurfaceRef(host: host, kind: .session(id: "a"))

    /// One shared session "a" that goes Live at 80x24 and answers each frame with a pong. `dropFirstDial`: the first
    /// dial fails on the client's first frame, so the session reconnects once.
    private static func directory(
        _ recorder: SentRecorder, perms: String = "read,write", dropFirstDial: Bool = false
    ) -> HostDirectory {
        let dials = Mutex(0)
        let drop: [ScriptStep] = dropFirstDial
            ? [.expectClient("drop the first dial", { _ in dials.withLock { n in defer { n += 1 }; return n > 0 } })] : []
        let script = MacScript(
            probe: MacProbe(sessions: [
                SessionMeta(id: "a", name: "name-a", status: "running", url: "https://mac.example.invalid:7444/sessions/a"),
            ], desktopAlways: false),
            sessionCaps: ["a": "CAP-a"],
            desktopCap: nil,
            terminal: [
                .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
                .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
                .server(.binary(Data([0x01]) + Data("mac$ ".utf8))),
                .server(.binary(Data([0x20]) + Data(#"{"offset":5}"#.utf8))),
            ] + drop + (0..<200).flatMap { _ in [ScriptStep.expectClient("any", { _ in true }), .server(.binary(Data([0x04])))] },
            desktop: [],
            sessionInfo: ["a": SessionInfo(id: "a", name: "name-a", status: "running", hostname: "scripted", perms: perms)],
            terminalFont: nil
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

    /// Each connect mints once and dials once.
    private func dials(_ recorder: SentRecorder) -> Int { recorder.resumes.count }

    private struct Hosted {
        let window: UIWindow
        let workspace: WorkspaceModel
        let model: TerminalSessionModel
    }

    /// WorkspaceRoot in a key window at regular width, nothing open yet. `laptop` replaces the shared preference.
    private func host(
        _ recorder: SentRecorder, perms: String = "read,write", posture: DuoPostureModel? = nil,
        laptop: LaptopModePreference? = nil, dropFirstDial: Bool = false
    ) async throws -> (UIWindow, WorkspaceModel) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.horizontalSizeClass = .regular
        let before = Set(SceneRegistry.shared.all.map(ObjectIdentifier.init))
        let directory = Self.directory(recorder, perms: perms, dropFirstDial: dropFirstDial)
        window.rootViewController = UIHostingController(rootView: WorkspaceRoot(
            window: .constant(WindowValue()), directory: directory, posture: posture).environment(laptop))
        window.makeKeyAndVisible()
        let isNew = { (model: WorkspaceModel) in !before.contains(ObjectIdentifier(model)) }
        #expect(await wait { SceneRegistry.shared.all.contains(where: isNew) })
        return (window, try #require(SceneRegistry.shared.all.first(where: isNew)))
    }

    /// WorkspaceRoot in a key window at regular width with session "a" open and live (WorkspaceModelTests' pattern).
    private func hostLive(
        _ recorder: SentRecorder, perms: String = "read,write", posture: DuoPostureModel? = nil,
        laptop: LaptopModePreference? = nil
    ) async throws -> Hosted {
        let (window, workspace) = try await host(recorder, perms: perms, posture: posture, laptop: laptop)
        workspace.open(Self.ref)
        let model = try #require(workspace.terminalModel(for: Self.ref))
        #expect(await wait { model.status == .live && model.container.window === window })
        return Hosted(window: window, workspace: workspace, model: model)
    }

    private func swap(_ hosted: Hosted, to sizeClass: UIUserInterfaceSizeClass) async {
        hosted.window.traitOverrides.horizontalSizeClass = sizeClass
        let split = sizeClass == .regular
        #expect(await wait {
            Self.hasSplit(hosted.window.rootViewController) == split && hosted.model.container.window === hosted.window
        })
        // Let the deferred adopt and any focus restore run.
        try? await Task.sleep(for: .milliseconds(600))
    }

    private func close(_ hosted: Hosted) {
        hosted.workspace.close()
        hosted.window.isHidden = true
    }

    @Test func swapKeepsShownKeyboard() async throws {
        let recorder = SentRecorder()
        let hosted = try await hostLive(recorder)
        defer { close(hosted) }
        let terminal = hosted.model.terminalView
        #expect(await wait { terminal.isFirstResponder })

        await swap(hosted, to: .compact)
        #expect(await wait(.seconds(5)) { terminal.isFirstResponder })
        await swap(hosted, to: .regular)
        #expect(await wait(.seconds(5)) { terminal.isFirstResponder })

        #expect(hosted.workspace.terminalModel(for: Self.ref) === hosted.model)
        #expect(dials(recorder) == 1)
        #expect(hosted.model.status == .live)
    }

    @Test func swapKeepsHiddenKeyboard() async throws {
        let recorder = SentRecorder()
        let hosted = try await hostLive(recorder)
        defer { close(hosted) }
        let terminal = hosted.model.terminalView
        #expect(await wait { terminal.isFirstResponder })
        _ = terminal.resignFirstResponder()
        #expect(!terminal.isFirstResponder)
        // A user's hide and a fold never share a run-loop turn; the container settles the hide on the next one.
        try await Task.sleep(for: .milliseconds(200))

        await swap(hosted, to: .compact)
        #expect(!terminal.isFirstResponder)
        await swap(hosted, to: .regular)
        #expect(!terminal.isFirstResponder)

        #expect(hosted.workspace.terminalModel(for: Self.ref) === hosted.model)
        #expect(dials(recorder) == 1)
        #expect(hosted.model.status == .live)
    }

    @Test func firstAppearanceStillFocuses() async throws {
        let writable = try await hostLive(SentRecorder())
        #expect(await wait { writable.model.terminalView.isFirstResponder })
        close(writable)

        let readOnly = try await hostLive(SentRecorder(), perms: "read")
        defer { close(readOnly) }
        #expect(await wait { readOnly.model.isReadOnly })
        try await Task.sleep(for: .milliseconds(500))
        #expect(!readOnly.model.terminalView.isFirstResponder)
    }

    @Test func postureChangeKeepsConnection() async throws {
        let recorder = SentRecorder()
        let posture = DuoPostureModel(synthetic: nil)
        let hosted = try await hostLive(recorder, posture: posture)
        defer { close(hosted) }
        let terminal = hosted.model.terminalView
        #expect(await wait { terminal.isFirstResponder })

        let size = hosted.window.bounds.size
        let fold = DuoRegion(
            kind: .division, frame: CGRect(x: (size.width - 40) / 2, y: 0, width: 40, height: size.height), isActive: true)
        func reading(_ regions: [DuoRegion], hinge: DuoHingeStatus) -> DuoPostureModel.Reading {
            DuoPostureModel.Reading(window: size, horizontal: .regular, vertical: .regular, regions: regions,
                                    hinge: hinge, verticalBars: false)
        }
        let flat = reading([DuoRegion(kind: .division, frame: fold.frame, isActive: false)], hinge: .fullyOpen)
        for next in [flat, reading([fold], hinge: .partiallyOpen), flat] {
            posture.update(next)
            #expect(posture.reading == next)
            try await Task.sleep(for: .milliseconds(400))
            #expect(hosted.model.status == .live)
            #expect(terminal.isFirstResponder)
        }
        #expect(dials(recorder) == 1)
        #expect(hosted.workspace.terminalModel(for: Self.ref) === hosted.model)
    }

    // MARK: Laptop mode (plan 06-05)

    private static func laptopPreference() throws -> LaptopModePreference {
        let defaults = try #require(UserDefaults(suiteName: "DuoContinuityTests-\(UUID().uuidString)"))
        return LaptopModePreference(defaults: defaults)
    }

    /// The window with a 40-point division across its middle: active is the propped-up pose, inactive is flat.
    private static func reading(_ size: CGSize, folded: Bool) -> DuoPostureModel.Reading {
        let fold = DuoRegion(kind: .division, frame: CGRect(x: 0, y: (size.height - 40) / 2, width: size.width, height: 40),
                             isActive: folded)
        return DuoPostureModel.Reading(window: size, horizontal: .regular, vertical: .regular, regions: [fold],
                                       hinge: folded ? .partiallyOpen : .fullyOpen, verticalBars: false)
    }

    private static func split(_ controller: UIViewController?) -> UISplitViewController? {
        guard let controller else { return nil }
        if let split = controller as? UISplitViewController { return split }
        return controller.children.lazy.compactMap { split($0) }.first
    }

    @Test func toggleDuringConnectKeepsModel() async throws {
        let recorder = SentRecorder()
        let posture = DuoPostureModel(synthetic: nil)
        let laptop = try Self.laptopPreference()
        let (window, workspace) = try await host(recorder, posture: posture, laptop: laptop)
        defer {
            workspace.close()
            window.isHidden = true
        }
        posture.update(Self.reading(window.bounds.size, folded: true))
        workspace.open(Self.ref)
        let model = try #require(workspace.terminalModel(for: Self.ref))
        for on in [true, false, true] {
            laptop.set(on)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await wait { model.status == .live && model.container.window === window })
        #expect(await wait { posture.surfaceMode == .laptop })
        #expect(await wait { model.terminalView.laptopKeyBar?.window === window })
        #expect(model.terminalView.inputAccessoryView == nil)
        #expect(dials(recorder) == 1)
        #expect(workspace.terminalModel(for: Self.ref) === model)
    }

    @Test func foldChangeDuringReconnectKeepsModel() async throws {
        let recorder = SentRecorder()
        let posture = DuoPostureModel(synthetic: nil)
        let laptop = try Self.laptopPreference()
        laptop.set(true)
        let (window, workspace) = try await host(recorder, posture: posture, laptop: laptop, dropFirstDial: true)
        defer {
            workspace.close()
            window.isHidden = true
        }
        let size = window.bounds.size
        posture.update(Self.reading(size, folded: false))
        workspace.open(Self.ref)
        let model = try #require(workspace.terminalModel(for: Self.ref))
        // Flat, propped up, flat, while the first dial drops and the second one comes up.
        for folded in [true, false, true, false] {
            try await Task.sleep(for: .milliseconds(150))
            posture.update(Self.reading(size, folded: folded))
        }
        #expect(await wait { dials(recorder) == 2 && model.status == .live })
        try await Task.sleep(for: .milliseconds(500))
        #expect(dials(recorder) == 2)
        #expect(model.status == .live)
        #expect(workspace.terminalModel(for: Self.ref) === model)
        #expect(posture.surfaceMode == .standard)
    }

    @Test func laptopArrangementIdempotent() async throws {
        let recorder = SentRecorder()
        let posture = DuoPostureModel(synthetic: nil)
        let laptop = try Self.laptopPreference()
        let hosted = try await hostLive(recorder, posture: posture, laptop: laptop)
        defer { close(hosted) }
        let terminal = hosted.model.terminalView
        #expect(await wait { terminal.isFirstResponder })
        posture.update(Self.reading(hosted.window.bounds.size, folded: true))
        let split = try #require(Self.split(hosted.window.rootViewController))
        // On this narrow host window the system may already show the detail alone; leaving must restore it as it was.
        let before = split.displayMode

        var frames: [CGRect] = []
        for on in [true, false, true] {
            laptop.set(on)
            #expect(await wait(.seconds(5)) { posture.surfaceMode == (on ? .laptop : .standard) })
            // Laptop shows the detail column alone (U-11) and hosts the laptop key bar instead of the accessory.
            #expect(await wait(.seconds(5)) { split.displayMode == (on ? .secondaryOnly : before) })
            #expect(await wait(.seconds(5)) { terminal.keyBarHostedDirectly == on })
            try await Task.sleep(for: .milliseconds(300))
            #expect(terminal.isFirstResponder)
            if on { frames.append(hosted.model.container.convert(hosted.model.container.bounds, to: nil)) }
        }
        #expect(frames.count == 2 && frames[0] == frames[1])
        #expect(terminal.laptopKeyBar?.window === hosted.window)
        #expect(dials(recorder) == 1)
        #expect(hosted.workspace.terminalModel(for: Self.ref) === hosted.model)
    }

    /// L9 without the pose: laptop mode to flat open hands the key bar back to the accessory and keeps the keyboard
    /// state, shown or hidden.
    @Test(arguments: [true, false]) func laptopToFlatKeepsKeyboard(shown: Bool) async throws {
        let recorder = SentRecorder()
        let posture = DuoPostureModel(synthetic: nil)
        let laptop = try Self.laptopPreference()
        laptop.set(true)
        let hosted = try await hostLive(recorder, posture: posture, laptop: laptop)
        defer { close(hosted) }
        let terminal = hosted.model.terminalView
        #expect(await wait { terminal.isFirstResponder })
        let size = hosted.window.bounds.size
        posture.update(Self.reading(size, folded: true))
        #expect(await wait(.seconds(5)) { posture.surfaceMode == .laptop && terminal.keyBarHostedDirectly })
        if !shown {
            _ = terminal.resignFirstResponder()
            try await Task.sleep(for: .milliseconds(200))
        }
        posture.update(Self.reading(size, folded: false))
        #expect(await wait(.seconds(5)) { posture.surfaceMode == .standard && !terminal.keyBarHostedDirectly })
        try await Task.sleep(for: .milliseconds(600))
        #expect(terminal.isFirstResponder == shown)
        #expect(dials(recorder) == 1)
    }

    /// L10 without the pose: laptop mode to book shows both columns, and leaving book afterwards gives back the columns
    /// from before laptop mode, not laptop's detail-only view.
    @Test func laptopToBookThenFlatRestoresColumns() async throws {
        let posture = DuoPostureModel(synthetic: nil)
        let laptop = try Self.laptopPreference()
        laptop.set(true)
        let hosted = try await hostLive(SentRecorder(), posture: posture, laptop: laptop)
        defer { close(hosted) }
        let split = try #require(Self.split(hosted.window.rootViewController))
        let size = hosted.window.bounds.size
        let flat = Self.reading(size, folded: false)
        posture.update(flat)
        try await Task.sleep(for: .milliseconds(300))
        let before = split.displayMode
        posture.update(Self.reading(size, folded: true))
        #expect(await wait(.seconds(5)) { posture.surfaceMode == .laptop && split.displayMode == .secondaryOnly })
        var book = flat
        book.regions = [DuoRegion(kind: .division, frame: CGRect(x: (size.width - 40) / 2, y: 0, width: 40, height: size.height),
                                  isActive: true)]
        book.hinge = .partiallyOpen
        posture.update(book)
        #expect(await wait(.seconds(5)) { posture.rootArrangement.mode == .book && split.displayMode != .secondaryOnly })
        // Past laptop's 0.25 s leave delay.
        try await Task.sleep(for: .milliseconds(500))
        #expect(split.displayMode != .secondaryOnly)
        posture.update(flat)
        #expect(await wait(.seconds(5)) { posture.surfaceMode == .standard && split.displayMode == before },
                "display mode \(split.displayMode.rawValue), before laptop \(before.rawValue)")
    }

    /// L10's frames without the pose: the Duo laptop pose (669x951), or flat, turned into book (951x669) puts the
    /// terminal on the trailing page and inside the window (06-03 F4: x 496.7, width 454.3). The sidebar narrows the
    /// detail from 631 to 496.3 points on the way; the old width used to stick (terminal to x 1018).
    @Test(arguments: [true, false]) func laptopToBookTerminalFitsTrailingPage(fromLaptop: Bool) async throws {
        let posture = DuoPostureModel(synthetic: nil)
        let laptop = try Self.laptopPreference()
        laptop.set(fromLaptop)
        let hosted = try await hostLive(SentRecorder(), posture: posture, laptop: laptop)
        defer { close(hosted) }
        let container = hosted.model.container
        let split = try #require(Self.split(hosted.window.rootViewController))
        let portrait = CGSize(width: 669, height: 951), landscape = CGSize(width: 951, height: 669)
        // The window's own posture reader re-reads on a resize: set the posture once the resize has settled.
        hosted.window.frame = CGRect(origin: .zero, size: portrait)
        try await Task.sleep(for: .milliseconds(400))
        posture.update(Self.reading(portrait, folded: true))
        #expect(await wait(.seconds(5)) { posture.surfaceMode == (fromLaptop ? .laptop : .standard) })
        try await Task.sleep(for: .milliseconds(400))
        hosted.window.frame = CGRect(origin: .zero, size: landscape)
        try await Task.sleep(for: .milliseconds(400))
        let fold = CGRect(x: 455.7, y: 0, width: 40, height: 669)
        var book = Self.reading(landscape, folded: false)
        book.regions = [DuoRegion(kind: .division, frame: fold, isActive: true)]
        book.hinge = .partiallyOpen
        posture.update(book)
        #expect(await wait(.seconds(5)) { posture.surfaceMode == .book })
        let frame = { container.convert(container.bounds, to: nil) }
        let fits = await wait(.seconds(5)) { frame().minX > fold.maxX && frame().maxX <= landscape.width + 1 }
        let columns = split.viewControllers.map { "\($0.view.convert($0.view.bounds, to: nil))" }
        #expect(fits, "terminal \(frame()) display mode \(split.displayMode.rawValue) columns \(columns)")
    }

    private static func hasSplit(_ controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        return controller is UISplitViewController || controller.children.contains { hasSplit($0) }
    }
}
