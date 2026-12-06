import UIKit
import XCTest

/// Shared base for the Phase 4 UI test classes, run by scripts/ui-sim.sh. Copies of the DeviceChecklistUITests
/// helpers (not a refactor of that class). Each row prints one `PORTTY-UI|device|row|result|detail` line; names are
/// never printed. Rows that send input run against the app's fake Macs (`-uitest-scripted`), never the real Mac.
@MainActor
class PorttyUITestCase: XCTestCase {
    let app = XCUIApplication()
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
        Self.skipQuiescence()
    }

    /// Once a terminal is open the app never reports "animations complete" (SwiftTerm keeps a timer-driven layer
    /// alive), so every XCUITest action waited 60 s. The tests wait for what they need explicitly instead.
    private static func skipQuiescence() {
        guard let cls = NSClassFromString("XCUIApplicationProcess") else { return }
        for name in ["shouldSkipPreEventQuiescence", "shouldSkipPostEventQuiescence"] {
            guard let method = class_getInstanceMethod(cls, NSSelectorFromString(name)) else { continue }
            let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
            method_setImplementation(method, imp_implementationWithBlock(yes))
        }
    }

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    var device: String { isPad ? "iPad" : "iPhone" }

    func report(_ row: String, _ result: String, _ detail: String) {
        print("PORTTY-UI|\(device)|\(row)|\(result)|\(detail)")
    }

    func env(_ key: String) -> String {
        ProcessInfo.processInfo.environment[key] ?? ""
    }

    /// `extra` takes `-uitest-scripted` for the fake Macs.
    func launch(reset: Bool, extra: [String] = []) {
        app.launchArguments = (reset ? ["-uitest-reset"] : []) + extra
        app.launch()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 15))
    }

    /// Attach to the running app, or start it with its cache (never a reset) if an earlier test failed and quit.
    func activate(extra: [String] = []) {
        if app.state == .notRunning {
            launch(reset: false, extra: extra)
        } else {
            app.activate()
        }
    }

    /// A Mac-side request answered by scripts/ui-sim.sh through files (the Simulator shares this Mac's file system).
    @discardableResult
    func mac(_ command: String, timeout: TimeInterval = 120) -> String {
        let dir = URL(fileURLWithPath: env("PORTTY_UI_RPC"))
        let id = String(format: "%.0f-%06d", Date().timeIntervalSince1970 * 1000, Int.random(in: 0..<1_000_000))
        let request = dir.appending(path: "req.\(id)")
        let response = dir.appending(path: "res.\(id)")
        do {
            try Data(command.utf8).write(to: dir.appending(path: "tmp.\(id)"))
            try FileManager.default.moveItem(at: dir.appending(path: "tmp.\(id)"), to: request)
        } catch {
            XCTFail("cannot write a Mac request: \(error)")
            return ""
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: response) {
                try? FileManager.default.removeItem(at: response)
                return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            usleep(200_000)
        }
        XCTFail("no answer to Mac request \(command.split(separator: " ").first ?? "")")
        return ""
    }

    func element(labelContains text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 10) {
        // Assert the wait's own result: a second `exists` query can land in a one-frame layout gap (a list row
        // unloaded mid-animation) and fail an element that is there; tap() re-resolves it.
        let found = element.waitForExistence(timeout: timeout)
        // The hierarchy helps a failed run; the script redacts names from the log.
        if !found { print(app.debugDescription) }
        XCTAssertTrue(found, "\(element) missing")
        element.tap()
    }

    func waitForNonExistence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !element.exists { return true }
            usleep(200_000)
        }
        return !element.exists
    }

    /// Plan 05-07: the Macs bar's + menu, then Open a Guest Link.
    func openGuestLinkSheet() {
        app.tapAddMenuItem("Open a Guest Link")
        XCTAssertTrue(app.navigationBars["Open a Guest Link"].waitForExistence(timeout: 5), "guest sheet missing")
    }

    /// iPhone: the navigation back button. iPad: nothing, the sidebar stays beside the detail column.
    func backToMacs() {
        guard !isPad else { return }
        let back = app.navigationBars.buttons["BackButton"].exists
            ? app.navigationBars.buttons["BackButton"] : app.navigationBars.buttons.element(boundBy: 0)
        tapWhenReady(back)
    }

    func addTypedMac(_ name: String) {
        XCTAssertFalse(name.isEmpty, "no Mac name")
        app.openAddMacs()
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Type a Mac name")).firstMatch)
        let field = app.textFields.firstMatch
        tapWhenReady(field)
        field.typeText(name)
        app.collectionViews.buttons["Add Mac"].tap()
        XCTAssertTrue(app.navigationBars["Macs"].waitForExistence(timeout: 5))
    }

    /// The row of `session` on any Mac ("{session}, {Mac}").
    func sessionRow(_ session: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", session + ",")).firstMatch
    }

    func terminal(_ session: String) -> XCUIElement {
        app.descendants(matching: .any)["\(session) terminal"]
    }

    func typeInTerminal(_ text: String) {
        app.typeText(text)
    }

    // MARK: Windows (iPad; moved from WorkspaceUITests for the device-replacement rows)

    var windowCount: Int {
        // Every connected window is in the tree, each with its own copy of the shared count.
        Int(element("workspace.windowCount").firstMatch.value as? String ?? "") ?? -1
    }

    /// How many windows show the session's terminal and how many say Live.
    func liveTerminals(_ session: String) -> (terminals: Int, live: Int) {
        let all = app.descendants(matching: .any)
        return (all.matching(identifier: "\(session) terminal").count,
                all.matching(NSPredicate(format: "label CONTAINS %@", "· Live")).count)
    }

    func waitForLiveTerminals(_ session: String, _ expected: Int, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let now = liveTerminals(session)
            if now.terminals >= expected && now.live >= expected { return true }
            usleep(500_000)
        }
        return false
    }

    func waitForWindowCount(_ expected: Int, timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if windowCount == expected { return true }
            usleep(250_000)
        }
        return windowCount == expected
    }

    func openInNewWindow(_ row: XCUIElement) {
        XCTAssertTrue(row.waitForExistence(timeout: 10), "row missing")
        row.press(forDuration: 1.2)
        tapWhenReady(app.buttons["Open in New Window"])
    }

    /// Screenshots go to the script's folder under build/ (gitignored); only reviewed, name-free ones are committed.
    func shot(_ name: String) {
        let url = URL(fileURLWithPath: env("PORTTY_UI_SHOTS")).appending(path: "\(name)-\(device).png")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
    }
}

extension XCUIApplication {
    /// The Macs bar's +: with the guest flag a menu ("Add", then its "Add a Mac" item), else the "Add Mac" button.
    func openAddMacs() {
        let bar = navigationBars["Macs"]
        let menu = bar.buttons["Add"]
        let plain = bar.buttons["Add Mac"]
        let deadline = Date().addingTimeInterval(10)
        while !menu.exists && !plain.exists && Date() < deadline { usleep(200_000) }
        guard menu.exists else { return plain.tap() }
        tapAddMenuItem("Add a Mac")
    }

    /// Opens the + menu and taps its `label` item. The checklist has its own "Add a Mac" and "Open a Guest Link"
    /// buttons, so the item is the match nearest the + button (the menu opens beside it).
    func tapAddMenuItem(_ label: String) {
        let menu = navigationBars["Macs"].buttons["Add"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "no Add menu")
        let before = buttons.matching(identifier: label).count
        // Read before the tap: an open menu hides the bar from the accessibility tree.
        let near = menu.frame
        menu.tap()
        let deadline = Date().addingTimeInterval(5)
        while buttons.matching(identifier: label).count <= before && Date() < deadline { usleep(200_000) }
        let distance = { (e: XCUIElement) in hypot(e.frame.midX - near.midX, e.frame.midY - near.midY) }
        let item = buttons.matching(identifier: label).allElementsBoundByIndex.min { distance($0) < distance($1) }
        XCTAssertNotNil(item, "\(label) item missing")
        item?.tap()
    }
}
