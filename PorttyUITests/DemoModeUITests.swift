import XCTest

/// Plan 05-01: the Demo Mode terminal tour (STORE-03). No Mac, no tailnet and no network: the demo Macs are built into
/// the app. `UI_NO_MAC=1 scripts/ui-sim.sh both -only-testing:PorttyUITests/DemoModeUITests`.
final class DemoModeUITests: PorttyUITestCase {
    private var banner: XCUIElement { element("demo.banner") }

    /// Starts in Demo Mode through the Debug launch argument (DM1 covers the visible entry).
    private func launchDemo() {
        launch(reset: true, extra: ["-uitest-demo"])
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "no Demo Mode banner")
    }

    private func openSession(_ session: String) {
        tapWhenReady(sessionRow(session), timeout: 20)
        XCTAssertTrue(terminal(session).waitForExistence(timeout: 20), "terminal missing")
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "never Live")
        sleep(1)  // past the replay grace
    }

    /// Opens Find in Scrollback, types `query` and waits for the count to read `expected`; returns the last count.
    private func find(_ query: String, expect expected: String = "1 of 1", timeout: TimeInterval = 10) -> String {
        tapWhenReady(app.navigationBars.buttons["Find in Scrollback"].firstMatch)
        let field = app.textFields.matching(NSPredicate(format: "label == %@ OR placeholderValue == %@",
                                                        "Find in scrollback", "Find in scrollback")).firstMatch
        tapWhenReady(field)
        field.typeText(query)
        let count = app.staticTexts["find.count"].firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if count.exists && count.label == expected { return expected }
            usleep(250_000)
        }
        return count.exists ? count.label : "no count"
    }

    private var status: XCUIElement { element("desktop.status") }

    /// Opens demo-studio's desktop and waits for "Desktop · Live"; false (with the row reported failed) otherwise.
    private func openDemoDesktop(_ row: String) -> Bool {
        launchDemo()
        tapWhenReady(app.buttons["Desktop, demo-studio"].firstMatch, timeout: 20)
        let deadline = Date().addingTimeInterval(15)
        while !(status.exists && status.label == "Desktop · Live"), Date() < deadline { usleep(250_000) }
        let live = status.exists && status.label == "Desktop · Live"
        if !live {
            let detail = "demo desktop never Live: \(status.exists ? status.label : "no status")"
            report(row, "fail", detail)
            XCTFail(detail)
        }
        return live
    }

    func testDM7_DemoDesktopLive() {
        guard openDemoDesktop("DM7") else { return }
        sleep(1)
        shot("dm7-demo-desktop")
        report("DM7", "pass", "demo-studio Desktop row -> Desktop · Live with no Mac")
    }

    /// Waits up to `timeout` for any element whose label contains `text` (short-lived toasts included).
    private func appears(_ text: String, timeout: TimeInterval = 5) -> Bool {
        element(labelContains: text).waitForExistence(timeout: timeout)
    }

    /// A desktop control: the regular toolbar's item `padID`, or (compact toolbar: iPhone, or an iPad detail column under
    /// 700 pt) Desktop Options then the item labelled `phoneLabel`.
    private func openDesktopControl(padID: String, phoneLabel: String) {
        if isPad, app.buttons[padID].firstMatch.waitForExistence(timeout: 2) {
            tapWhenReady(app.buttons[padID].firstMatch)
        } else {
            tapWhenReady(app.buttons["desktop.options"].firstMatch)
            tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", phoneLabel)).firstMatch)
        }
    }

    /// The desktop half of the tour (CONTEXT D-09, D-21): sound and clipboard notes, Display 2, the scripted lock and
    /// the any-password unlock, then Exit Demo. Nothing here can reach a Mac: Demo Mode has none.
    func testDM8_DemoDesktopTour() {
        guard openDemoDesktop("DM8") else { return }
        var steps: [String] = []

        tapWhenReady(app.buttons["desktop.sound"].firstMatch)
        let sound = appears("Sound isn't available in Demo Mode.")
        steps.append("sound note \(sound)")

        openDesktopControl(padID: "desktop.show", phoneLabel: "Show...")
        let display2 = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Display 2")).firstMatch
        let offered = display2.waitForExistence(timeout: 5) && appears("Sample window", timeout: 1)
        if offered { display2.tap() }
        let switched = offered && appears("Showing Display 2")
        steps.append("Display 2 offered \(offered), switched \(switched)")

        openDesktopControl(padID: "desktop.clipboard", phoneLabel: "Clipboard...")
        tapWhenReady(app.buttons["desktop.clipboard.copy"].firstMatch)
        let clip = appears("Clipboard isn't connected in Demo Mode.")
        steps.append("clipboard note \(clip)")

        openDesktopControl(padID: "desktop.sendKeys", phoneLabel: "Send Keys")
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Lock Screen...")).firstMatch)
        tapWhenReady(app.alerts.buttons["Lock Screen"].firstMatch)
        let card = element("desktop.lockCard").waitForExistence(timeout: 5)
        let field = app.secureTextFields["desktop.unlock.password"].firstMatch
        if !field.waitForExistence(timeout: 3), element("desktop.unlock").exists { element("desktop.unlock").tap() }
        let sheet = field.waitForExistence(timeout: 5)
        let help = appears("Demo Mode accepts any password and doesn't send or save it.", timeout: 2)
        if sheet {
            field.tap()
            field.typeText("x")
            tapWhenReady(app.buttons["desktop.unlock.submit"].firstMatch)
        }
        let unlocked = appears("Mac unlocked. It locks again after you disconnect.", timeout: 8)
        steps.append("lock card \(card), sheet \(sheet), demo help \(help), unlocked toast \(unlocked)")
        shot("dm8-demo-unlocked")

        if !isPad { tapWhenReady(app.buttons["BackButton"].firstMatch) }
        tapWhenReady(app.buttons["Exit Demo"].firstMatch)
        let exited = waitForNonExistence(banner, timeout: 5)
        steps.append("Exit Demo \(exited)")

        let ok = sound && switched && clip && card && sheet && help && unlocked && exited
        let detail = steps.joined(separator: "; ")
        report("DM8", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testDM1_TryDemoFromEmptyList() {
        launch(reset: true)
        tapWhenReady(app.buttons["Try Demo Mode"])
        let bannerShown = banner.waitForExistence(timeout: 10)
        let studioShown = element(labelContains: "demo-studio").waitForExistence(timeout: 10)
        XCTAssertTrue(bannerShown && studioShown, "banner \(bannerShown), demo-studio \(studioShown)")
        shot("dm1-demo-list")
        openSession("shell")
        typeInTerminal("help\n")
        let count = find("Commands in Demo Mode")
        shot("dm1-help")
        let ok = count == "1 of 1"
        let detail = "Try Demo Mode -> banner and demo-studio; shell help -> find count \"\(count)\""
        report("DM1", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testDM2_BuildLogScrollsAndFinds() {
        launchDemo()
        openSession("build")
        let count = find("Build succeeded")
        shot("dm2-build-find")
        let ok = count == "1 of 1"
        let detail = "build replay -> find Build succeeded \"\(count)\""
        report("DM2", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testDM3_CannedCommands() {
        launchDemo()
        openSession("shell")
        typeInTerminal("ls\n")
        typeInTerminal("foo\n")
        let count = find("not available in Demo Mode")
        shot("dm3-canned")
        let ok = count == "1 of 1"
        let detail = "ls then foo -> find not available \"\(count)\""
        report("DM3", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testDM4_ServerIsReadOnly() {
        launchDemo()
        openSession("server")
        let readOnly = element(labelContains: "Read-only").waitForExistence(timeout: 5)
        let noKeyboard = !app.buttons["Show Keyboard"].exists && !app.buttons["Hide Keyboard"].exists
        sleep(5)  // the opening log holds two status lines; the live line adds one every 2 s
        let count = find("GET /status 200 4 ms", expect: "", timeout: 3)
        let total = count.wholeMatch(of: /\d+ of (\d+)/).flatMap { Int($0.1) } ?? 0
        shot("dm4-server")
        let ok = readOnly && noKeyboard && total >= 3
        let detail = "Read-only label \(readOnly); no keyboard toggle \(noKeyboard); status lines after 5 s \"\(count)\""
        report("DM4", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testDM5_LaptopNothingShared() {
        launchDemo()
        let laptop = element(labelContains: "demo-laptop").waitForExistence(timeout: 10)
        let nothing = app.staticTexts["Nothing shared"].waitForExistence(timeout: 10)
        let exitShown = app.buttons["Exit Demo"].exists
        let noAddOrSettings = !app.buttons["Add Mac"].exists && !app.buttons["Settings"].exists
        shot("dm5-demo-list")
        let ok = laptop && nothing && exitShown && noAddOrSettings
        let detail = "demo-laptop \(laptop); Nothing shared \(nothing); Exit Demo \(exitShown); no + or Settings \(noAddOrSettings)"
        report("DM5", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }

    func testDM6_ExitDemoRestoresList() {
        launchDemo()
        tapWhenReady(app.buttons["Exit Demo"])
        let restored = app.buttons["Add a Mac"].waitForExistence(timeout: 10)
        let bannerGone = waitForNonExistence(banner, timeout: 5)
        shot("dm6-exited")
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 15))
        let startsOff = app.buttons["Try Demo Mode"].waitForExistence(timeout: 10) && !banner.exists
        let ok = restored && bannerGone && startsOff
        let detail = "Exit Demo -> empty list with Add a Mac \(restored), banner gone \(bannerGone); relaunch -> Demo Mode off \(startsOff)"
        report("DM6", ok ? "pass" : "fail", detail)
        XCTAssertTrue(ok, detail)
    }
}
