#if GUEST_LINKS
import Foundation
import PorttyKit
import Testing
import UIKit
@testable import Portty

/// The guest desktop's chrome and copy (plan 05-09), driven by scripted page events (no web view, no Mac).
@MainActor
@Suite("GuestChromeTests")
struct GuestChromeTests {
    final class Posted {
        var all: [String] = []
    }

    private static func model() throws -> (DesktopSessionModel, Posted) {
        let link = try GuestSessionTests.link()
        let model = DesktopSessionModel(
            host: try MacHost(link.host), backend: GuestSessionTests.backend([.waiting]), mode: .guest(link))
        let posted = Posted()
        model.post = { posted.all.append($0) }
        return (model, posted)
    }

    private static func rights(control: Bool = false, clipboard: Bool = false, unlock: Bool = false) -> ViewerEvent {
        .rights(DesktopRights(control: control, clipboard: clipboard, surface: false, unlock: unlock, audio: true))
    }

    /// The last page mode command's mode (touchMode commands also carry a "mode" field).
    private static func lastMode(_ posted: Posted) -> String? {
        posted.all.compactMap { json -> String? in
            let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
            return fields?["c"] as? String == "mode" ? fields?["mode"] as? String : nil
        }.last
    }

    private static func keyRowTitles(_ model: DesktopSessionModel) -> [String] {
        DesktopKeyRow.sendKeysMenu(model).flatMap { ($0 as? UIMenu)?.children ?? [$0] }.compactMap { ($0 as? UIAction)?.title }
    }

    // MARK: Task 2: chrome follows the host's grants

    @Test func noRightsHidesEverythingThatDrivesTheMac() throws {
        let (model, _) = try Self.model()
        model.apply(Self.rights())
        #expect(model.mode == .view)
        #expect(model.sendKeys == nil)
        #expect(model.availability(.clipboard).hidden)
        #expect(model.availability(.picker).hidden)
        #expect(model.availability(.control).hidden)
    }

    @Test func controlShowsSendKeysWithoutLockScreen() throws {
        let (model, _) = try Self.model()
        model.apply(Self.rights(control: true))
        #expect(model.mode == .control)
        #expect(model.sendKeys != nil)
        #expect(!model.offersLockScreen)
        #expect(!Self.keyRowTitles(model).contains(SendKeysChord.lockScreen.title))
        #expect(Self.keyRowTitles(model).count == SendKeysChord.allCases.count - 1)
        #expect(model.availability(.clipboard).hidden)
        #expect(model.availability(.picker).hidden)
        // Even a direct pick of Lock Screen asks nothing and sends nothing.
        model.sendKeys(.lockScreen)
        #expect(!model.confirmingLock)
    }

    @Test func clipboardOnlyOffersCopyButNotPaste() throws {
        let (model, _) = try Self.model()
        model.apply(Self.rights(clipboard: true))
        #expect(!model.availability(.clipboard).hidden)
        #expect(!model.availability(.clipboard).disabled)
        #expect(model.mode == .view)
        model.apply(Self.rights(control: true, clipboard: true))
        #expect(model.mode == .control)
        #expect(model.availability(.picker).hidden)
    }

    /// T-05-25: whatever a rights message says, a guest never gets Unlock, the sheet or its privacy cover.
    @Test func aGuestIsNeverOfferedUnlock() throws {
        let (model, posted) = try Self.model()
        model.apply(Self.rights(control: true, clipboard: true, unlock: true))
        model.apply(.state(.locked, locked: true))
        #expect(!model.canUnlock)
        #expect(!model.showingUnlock)
        #expect(!model.sendUnlock("not-a-password"))
        #expect(!posted.all.contains { $0.contains("not-a-password") })
        let shown = DesktopPresentation.make(
            status: .live, hasPicture: true, stillTrying: false, backOnline: false, macName: "my-mac", locked: true,
            canUnlock: model.canUnlock)
        #expect(shown.lockCard == .atMac)
        #expect(GuestCopy.lockCard == "This Mac is locked. Ask the person at the Mac to unlock it.")
    }

    @Test func rightsChangesRaiseTheirToastsInOrder() throws {
        let (model, _) = try Self.model()
        var toasts: [String?] = []
        for event in [Self.rights(), Self.rights(control: true), Self.rights(), Self.rights(clipboard: true), Self.rights()] {
            model.apply(event)
            toasts.append(model.toast?.text)
            model.clearToast(model.toast?.id ?? 0)
        }
        #expect(toasts == [
            nil, "You can now click and type on this Mac", "Control was turned off",
            "You can now copy text to and from this Mac", "Clipboard was turned off",
        ])
        // One message granting both says both: toasts never stack.
        model.apply(Self.rights(control: true, clipboard: true))
        #expect(model.toast?.text == "You can now click and type on this Mac. You can now copy text to and from this Mac")
    }

    @Test func aGrantSwitchesToControlAndARevokeDropsToViewOnly() throws {
        let (model, posted) = try Self.model()
        var keyboard: [Bool] = []
        model.setKeyboard = { keyboard.append($0) }
        model.apply(Self.rights())
        model.apply(Self.rights(control: true))
        #expect(model.mode == .control)
        #expect(Self.lastMode(posted) == "control")
        // A View Only chosen earlier does not survive a new grant.
        model.setMode(.view)
        model.apply(Self.rights())
        model.keyboardUp = true
        model.apply(Self.rights(control: true))
        #expect(model.mode == .control)
        model.apply(Self.rights())
        #expect(model.mode == .view)
        #expect(Self.lastMode(posted) == "view")
        #expect(keyboard == [false])
    }

    @Test func leaseBannersShowWhoHoldsControlOnlyWithControl() throws {
        let (model, _) = try Self.model()
        model.apply(.lease(GuestLease(state: .other, name: "Ada")))
        #expect(model.leaseShown == nil)
        model.apply(Self.rights(control: true))
        let ada = try #require(model.leaseShown)
        #expect(GuestCopy.leaseBanner(ada) == GuestCopy.LeaseBanner(
            icon: "hand.raised.fill", role: .neutral, title: "Ada is controlling",
            body: "Your clicks and typing wait until they stop."))
        let shown = DesktopPresentation.make(
            status: .live, hasPicture: true, stillTrying: false, backOnline: false, macName: "my-mac", lease: ada)
        #expect(shown.notices == [.lease(ada)])
        #expect(GuestCopy.leaseBanner(GuestLease(state: .owner, name: ""))?.title == "The person at the Mac is controlling")
        #expect(GuestCopy.leaseBanner(GuestLease(state: .physical, name: ""))?.title == "Someone is using this Mac")
        let paused = try #require(GuestCopy.leaseBanner(GuestLease(state: .unavailable, name: "")))
        #expect(paused.title == "Control paused")
        #expect(paused.role == .attention)
        for state in [GuestLeaseState.you, .free] {
            #expect(GuestCopy.leaseBanner(GuestLease(state: state, name: "")) == nil)
            let none = DesktopPresentation.make(
                status: .live, hasPicture: true, stillTrying: false, backOnline: false, macName: "my-mac",
                lease: GuestLease(state: state, name: ""))
            #expect(none.notices.isEmpty)
        }
    }

    /// T-05-26: the name is shown as given; DesktopNoticeBanner renders it with Text(verbatim:).
    @Test func aLeaseNameIsShownVerbatim() {
        let name = "**x** [link](https://example.invalid)"
        #expect(GuestCopy.leaseBanner(GuestLease(state: .other, name: name))?.title == "\(name) is controlling")
    }

    @Test func viewOnlyTapsAndTheFirstPictureHaveGuestToasts() throws {
        let (model, _) = try Self.model()
        model.apply(Self.rights())
        model.apply(.picture(true))
        #expect(model.toast?.text == GuestCopy.youreIn)
        model.apply(.inputBlocked(reason: "viewOnly"))
        #expect(model.toast?.text == "View only. Ask the person at the Mac to allow control.")
        model.apply(.picture(false))
        model.apply(.picture(true))
        #expect(model.toast?.text != GuestCopy.youreIn)
    }
}
#endif
