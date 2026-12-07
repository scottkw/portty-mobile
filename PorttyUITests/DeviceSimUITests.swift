import XCTest

/// Plan 04-13: Simulator stand-ins for the iPad device rows the user accepted as gaps (I1, I2, I6), on the app's fake
/// Macs only (`-uitest-scripted`, names under .example); no key, tap or request reaches a real Mac.
/// `UI_NO_MAC=1 scripts/ui-sim.sh ipad -only-testing:PorttyUITests/DeviceSimUITests`. What the Simulator cannot drive
/// (window resize, side-by-side windows) is reported as `device` in the detail, never as a pass.
final class DeviceSimUITests: PorttyUITestCase {
    static let scripted = ["-uitest-scripted"]
    static let longSession = "claude-code-refactoring-the-relay-reconnect-state-machine"

    private var live: XCUIElement { element(labelContains: "· Live") }

    /// Each connected window's scene title. snapshot() throws (instead of failing the test) for a window closing mid-read.
    private func titles() -> [String] {
        let query = app.descendants(matching: .any).matching(identifier: "workspace.windowTitle")
        return (0..<query.count).compactMap { try? query.element(boundBy: $0).snapshot().value as? String }
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(250_000)
        }
        return condition()
    }

    /// I1-sim: five windows, close one, relaunch. Drag-out to the screen edge is not drivable here (device gap).
    func testI1_FiveWindowsCloseOneRestore() throws {
        guard isPad else { throw XCTSkip("iPad only: several windows") }
        launch(reset: true, extra: Self.scripted)
        addTypedMac("studio.example")
        tapWhenReady(sessionRow("shell"), timeout: 20)
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
        let base = windowCount
        for (index, session) in [Self.longSession, "shell", Self.longSession, "shell"].enumerated() {
            openInNewWindow(sessionRow(session))
            _ = waitForWindowCount(base + index + 1)
        }
        let five = waitForWindowCount(base + 4)
        // Windows behind the one in front may not expose their status line, so the terminals are counted, Live recorded.
        let liveAll = waitFor(20) { liveTerminals("shell").terminals >= 3 } && live.exists
        let titlesBefore = titles()
        // Each new window shows the row it was opened from, not the last surface (duo-new-window-blank).
        let ownSurfaces = titlesBefore.filter { $0 == Self.longSession }.count == 2
        shot("i1-five-windows")

        // Close Window (Cmd+W) closes the window in front, the last one opened: the Simulator cannot bring a middle
        // window forward. A throwaway chord first: the Simulator drops the first hardware key while a soft keyboard is up.
        app.typeKey("0", modifierFlags: .command)
        app.typeKey("w", modifierFlags: .command)
        // Counted by window titles: workspace.windowCount lagged behind a closed window in the first run.
        let closed = waitFor(10) { titles().count == 4 }
        let frontAfterClose = live.waitForExistence(timeout: 20)
        let titlesAfterClose = titles()

        XCUIDevice.shared.press(.home)
        sleep(3)  // SwiftUI saves scene state on background
        app.terminate()
        launch(reset: false, extra: Self.scripted)
        let restoredLive = live.waitForExistence(timeout: 20)
        // The fake Macs keep no host cache across launches (UITestMacs: cacheFile nil, the typed Mac is gone), so a
        // restored window is titled by its session id ("long"); on a device the cached list supplies the name.
        let titleSet: Set<String> = ["shell", "long", Self.longSession]
        _ = waitFor(5) { !titles().isEmpty }
        let restoredTitles = titles()
        let restoredCount = windowCount
        shot("i1-restored")

        let titled = !restoredTitles.isEmpty && restoredTitles.allSatisfy(titleSet.contains)
        let ok = base >= 1 && five && liveAll && ownSurfaces && closed && frontAfterClose && restoredLive && titled
        let detail = "windows \(base) -> five \(five) (titles \(titlesBefore), own surfaces \(ownSurfaces), \(liveTerminals("shell").live) Live); Cmd+W closed a window \(closed) (windowCount \(windowCount)), next window Live \(frontAfterClose), titles \(titlesAfterClose); relaunch: front window Live with no tap \(restoredLive), connected windows \(restoredCount) titled \(restoredTitles) (iOS connects only foreground scenes at launch); drag-out and closing a middle window: device"
        report("I1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// I2-sim: a Stage Manager style resize if the Simulator can drive one, then a network drop on the porch fake Mac
    /// (its first typed key fails the connection and dials fail for 6 s): Reconnecting..., Back online, sidebar and
    /// keyboard kept.
    func testI2_ResizeAndNetworkDrop() throws {
        guard isPad else { throw XCTSkip("iPad only: the sidebar and window resize") }
        launch(reset: true, extra: Self.scripted)
        addTypedMac("porch.example")
        tapWhenReady(sessionRow("shell"), timeout: 20)
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
        let sidebar = element("workspace.sidebar")

        // Resize: drag the window's bottom-right corner (iPadOS 26 windowed apps) to half width and back.
        let window = app.windows.firstMatch
        let full = window.frame
        let screen = springboard.frame
        var resize = "device (the Simulator runs the app full screen: frame \(Int(full.width))x\(Int(full.height)) on \(Int(screen.width))x\(Int(screen.height)))"
        var resizeOK = true
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: full.width - 4, dy: full.height - 4))
        corner.press(forDuration: 0.5, thenDragTo: corner.withOffset(CGVector(dx: -full.width / 2, dy: 0)))
        sleep(2)
        let narrow = app.windows.firstMatch.frame
        if narrow.width < full.width - 50 {
            let sidebarHidden = !sidebar.exists
            let liveNarrow = live.exists
            let back = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                .withOffset(CGVector(dx: narrow.width - 4, dy: narrow.height - 4))
            back.press(forDuration: 0.5, thenDragTo: back.withOffset(CGVector(dx: full.width - narrow.width, dy: 0)))
            sleep(2)
            let sidebarBack = sidebar.waitForExistence(timeout: 5)
            let liveWide = live.exists && !element(labelContains: "Reconnecting...").exists
            resizeOK = liveNarrow && sidebarBack && liveWide
            resize = "narrow \(Int(narrow.width)) pt: sidebar hidden \(sidebarHidden), Live \(liveNarrow); wide again: sidebar back \(sidebarBack), Live with no Reconnecting \(liveWide)"
        }

        // Network drop with the soft keyboard up (the terminal takes it when it opens).
        let keyboardBefore = app.buttons["Hide Keyboard"].firstMatch.exists
        app.typeText("x")
        let banner = element(labelContains: "Typing resumes when the session is back").waitForExistence(timeout: 10)
        shot("i2-reconnecting")
        let backOnline = element(labelContains: "Back online").waitForExistence(timeout: 30)
        let liveAgain = live.waitForExistence(timeout: 10)
        let keyboardAfter = app.buttons["Hide Keyboard"].firstMatch.exists && !app.buttons["Show Keyboard"].exists
        let sidebarKept = sidebar.exists
        shot("i2-back-online")

        let ok = resizeOK && keyboardBefore && banner && backOnline && liveAgain && keyboardAfter && sidebarKept
        let detail = "resize: \(resize); drop: keyboard up before \(keyboardBefore), Reconnecting banner \(banner), Back online \(backOnline), Live again \(liveAgain), keyboard still up \(keyboardAfter), sidebar kept \(sidebarKept); Slide Over and real Wi-Fi: device"
        report("I2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    /// I6-sim: with the lock on and two windows, Home relocks once and the window in front shows the lock until a
    /// match. Two windows side by side are not drivable in the Simulator (device).
    func testI6_LockWithTwoWindows() throws {
        guard isPad else { throw XCTSkip("iPad only: two windows") }
        launch(reset: true, extra: ["-uitest-biometrics", "match"] + Self.scripted)
        app.navigationBars["Macs"].buttons["Settings"].tap()
        let toggle = app.switches["settings.lock.toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        tapWhenReady(toggle.switches.firstMatch)
        let on = waitFor { (toggle.value as? String) == "1" }
        app.buttons["Close Settings"].tap()
        addTypedMac("studio.example")
        tapWhenReady(sessionRow("shell"), timeout: 20)
        XCTAssertTrue(live.waitForExistence(timeout: 20), "never Live")
        let base = windowCount
        openInNewWindow(sessionRow("shell"))
        let two = waitForWindowCount(base + 1) && waitForLiveTerminals("shell", 2)
        let lockCount = { Int(self.element("lock.count").firstMatch.value as? String ?? "") ?? -1 }
        let before = lockCount()
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        let relockedOnce = waitFor(10) { lockCount() == before + 1 }
        sleep(1)
        let once = lockCount() == before + 1
        let lifted = waitForNonExistence(element("lock.cover").firstMatch, timeout: 10)
        let liveAfter = live.waitForExistence(timeout: 10)
        let ok = on && two && relockedOnce && once && lifted && liveAfter
        let detail = "lock on \(on); two windows Live \(two); Home and return: relocked \(relockedOnce), exactly once \(once), cover lifted on a match \(lifted), session Live \(liveAfter); side-by-side covers and focus flicker: device"
        report("I6", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
