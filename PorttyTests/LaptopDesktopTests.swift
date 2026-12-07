import Foundation
import PorttyKit
import SwiftUI
import Testing
import UIKit
@testable import Portty

/// Plan 06-07: the desktop's lower region in laptop mode: rects, the lower content and chrome rules, where the key row
/// lives and what its pinned key reads.
@MainActor
@Suite("LaptopDesktopTests")
struct LaptopDesktopTests {
    private static let arrangement = DuoArrangement(
        mode: .laptop, content: CGRect(x: 0, y: 0, width: 834, height: 584),
        fold: CGRect(x: 0, y: 585, width: 834, height: 40), lower: CGRect(x: 0, y: 626, width: 834, height: 568))

    /// A model whose hello granted (or refused) control.
    private static func model(control: Bool = true) async throws -> DesktopSessionModel {
        let backend = ScriptedMacBackend(script: MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true), sessionCaps: [:], desktopCap: "SCRIPTED-DESKTOP-CAP-7c2d",
            terminal: [], desktop: [], desktopOpenFailures: []))
        let name = "LaptopDesktopTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let model = DesktopSessionModel(
            host: try MacHost("mac.example.invalid"), backend: backend, touchStore: DesktopTouchModeStore(defaults: defaults))
        model.post = { _ in }
        _ = await model.handle(#"{"v":1,"t":"event","e":"rights","d":{"control":\#(control),"clipboard":true,"surface":true,"unlock":false,"audio":false}}"#)
        return model
    }

    /// Stage is the content; the pad is inset 8 from the lower region's sides and top and ends 8 points above the
    /// 52-point key row. A key row carried above the fold band's bottom shrinks the stage to end 8 points above it.
    @Test func laptopRectsMatchSpec() throws {
        let layout = try #require(DesktopScreen.laptopLayout(Self.arrangement))
        let lower = try #require(Self.arrangement.lower)
        #expect(layout.stage == Self.arrangement.content)
        #expect(layout.pad.minX == lower.minX + 8 && layout.pad.maxX == lower.maxX - 8)
        #expect(layout.pad.minY == lower.minY + 8)
        #expect(layout.pad.maxY == lower.maxY - DesktopKeyRow.height - 8)
        // Keyboard below the fold (iPad synthetic fold): nothing changes.
        #expect(layout.fitting(keyRowTop: nil) == layout)
        #expect(layout.fitting(keyRowTop: 860) == layout)
        // Keyboard top at the fold's top (the Duo's laptop pose): the stage ends 8 points above the key row.
        let fitted = layout.fitting(keyRowTop: 585 - DesktopKeyRow.height)
        #expect(fitted.stage.maxY == 585 - DesktopKeyRow.height - 8)
        #expect(fitted.pad == layout.pad && fitted.fold == layout.fold && fitted.frame == layout.frame)
    }

    /// WR-03: a fold that starts half a point outside the window (usableRegions admits up to 1) reaches the page clipped
    /// to the web view, never with a negative origin the page would reject.
    @Test func laptopJSONClipsRectsToTheWebView() throws {
        let edge = DuoArrangement(
            mode: .laptop, content: Self.arrangement.content,
            fold: CGRect(x: -0.5, y: 585, width: 835, height: 40), lower: Self.arrangement.lower)
        let json = try #require(DesktopScreen.laptopLayout(edge)).json
        #expect(json.hasSuffix(#""fold":{"x":0.0,"y":585.0,"w":834.0,"h":40.0}}"#))
    }

    @Test func lowerContentRules() {
        typealias Chrome = LaptopDesktopChrome
        #expect(Chrome.lowerContent(viewOnly: true, guestWithoutControl: false, live: true)
            == .message("View Only is on. Switch to Control in Desktop Options to use the trackpad."))
        #expect(Chrome.lowerContent(viewOnly: false, guestWithoutControl: true, live: true)
            == .message("View only. Ask the person at the Mac to allow control."))
        // Not live (connecting, reconnecting, can't reach, a guest at the Admit prompt or after its ending).
        #expect(Chrome.lowerContent(viewOnly: false, guestWithoutControl: false, live: false) == .padAndKeyRow(enabled: false))
        // The limits explain themselves whatever the picture does.
        #expect(Chrome.lowerContent(viewOnly: true, guestWithoutControl: false, live: false)
            == .message("View Only is on. Switch to Control in Desktop Options to use the trackpad."))
        #expect(Chrome.lowerContent(viewOnly: false, guestWithoutControl: false, live: true) == .padAndKeyRow(enabled: true))
    }

    @Test func chromeRules() {
        #expect(LaptopDesktopChrome.showsTouchSection(laptop: true) == false)
        #expect(LaptopDesktopChrome.showsTouchSection(laptop: false))
        #expect(LaptopDesktopChrome.showsToolbarKeyboardToggle(laptop: true, viewOnly: false) == false)
        #expect(LaptopDesktopChrome.showsToolbarKeyboardToggle(laptop: false, viewOnly: false))
        #expect(LaptopDesktopChrome.showsToolbarKeyboardToggle(laptop: false, viewOnly: true) == false)
    }

    @Test func keyRowPlacement() async throws {
        let model = try await Self.model()
        let input = DesktopKeyInput(model: model)
        #expect(input.inputAccessoryView === input.keyRow)
        input.keyRowHostedDirectly = true
        #expect(input.inputAccessoryView == nil)
        input.keyRowHostedDirectly = false
        #expect(input.inputAccessoryView === input.keyRow)
        let viewOnly = DesktopKeyInput(model: try await Self.model(control: false))
        #expect(viewOnly.inputAccessoryView == nil)
        viewOnly.keyRowHostedDirectly = true
        #expect(viewOnly.inputAccessoryView == nil)
    }

    @Test func pinnedKeyLabel() async throws {
        let model = try await Self.model()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let input = DesktopKeyInput(model: model)
        window.addSubview(input)
        window.isHidden = false
        defer { window.isHidden = true }
        let row = input.laptopKeyRow
        #expect(row.hideButton.accessibilityLabel == "Show Keyboard")
        row.hideButton.sendActions(for: .touchUpInside)
        #expect(input.isFirstResponder)
        #expect(row.hideButton.accessibilityLabel == "Hide Keyboard")
        row.hideButton.sendActions(for: .touchUpInside)
        #expect(!input.isFirstResponder)
        #expect(row.hideButton.accessibilityLabel == "Show Keyboard")
        // Outside laptop mode the Phase 3 Hide key is unchanged.
        #expect(input.keyRow.hideButton.accessibilityLabel == "Hide Keyboard")
    }

    /// The rendered lower region: the slot takes the laptop key row (accessory dropped), follows `enabled`, and gives
    /// the row back when the View Only message replaces it.
    @Test func lowerRegionHostsTheKeyRowThenTheMessage() async throws {
        let model = try await Self.model()
        let input = DesktopKeyInput(model: model)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.addSubview(input)
        let host = UIHostingController(rootView: LaptopDesktopLower(
            input: input, content: .padAndKeyRow(enabled: false), messageHeight: 300))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let row = input.laptopKeyRow
        #expect(await wait { row.superview is KeyRowSlotView && row.frame.height > 0 })
        #expect(input.keyRowHostedDirectly)
        #expect(input.inputAccessoryView == nil)
        #expect(row.rowButtons.allSatisfy { !$0.isEnabled })

        host.rootView = LaptopDesktopLower(input: input, content: .padAndKeyRow(enabled: true), messageHeight: 300)
        #expect(await wait { row.rowButtons.allSatisfy(\.isEnabled) })

        let text = "View Only is on. Switch to Control in Desktop Options to use the trackpad."
        host.rootView = LaptopDesktopLower(input: input, content: .message(text), messageHeight: 300)
        #expect(await wait { row.superview == nil && !input.keyRowHostedDirectly })
        #expect(input.inputAccessoryView === input.keyRow)
    }

    private func wait(_ timeout: Duration = .seconds(5), until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}
