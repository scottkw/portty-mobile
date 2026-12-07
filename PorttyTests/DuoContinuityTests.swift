import Foundation
import PorttyKit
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

    /// One shared session "a" that goes Live at 80x24 and answers each frame with a pong.
    private static func directory(_ recorder: SentRecorder, perms: String = "read,write") -> HostDirectory {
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
            ] + (0..<200).flatMap { _ in [ScriptStep.expectClient("any", { _ in true }), .server(.binary(Data([0x04])))] },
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

    /// WorkspaceRoot in a key window at regular width with session "a" open and live (WorkspaceModelTests' pattern).
    private func hostLive(
        _ recorder: SentRecorder, perms: String = "read,write", posture: DuoPostureModel? = nil
    ) async throws -> Hosted {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.horizontalSizeClass = .regular
        let before = Set(SceneRegistry.shared.all.map(ObjectIdentifier.init))
        window.rootViewController = UIHostingController(rootView: WorkspaceRoot(
            window: .constant(WindowValue()), directory: Self.directory(recorder, perms: perms), posture: posture))
        window.makeKeyAndVisible()
        let isNew = { (model: WorkspaceModel) in !before.contains(ObjectIdentifier(model)) }
        #expect(await wait { SceneRegistry.shared.all.contains(where: isNew) })
        let workspace = try #require(SceneRegistry.shared.all.first(where: isNew))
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

    private static func hasSplit(_ controller: UIViewController?) -> Bool {
        guard let controller else { return false }
        return controller is UISplitViewController || controller.children.contains { hasSplit($0) }
    }
}
