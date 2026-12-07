import XCTest

/// The DEBUG `duo.inputs` readout: `h=… v=… division=… occlusions=… hinge=… bars=… window=WxH`.
struct DuoReadout {
    var horizontal: String
    var vertical: String
    var division: String
    var occlusions: Int
    var hinge: Bool
    var verticalBars: Bool
    var window: CGSize
    var raw: String

    init?(_ text: String) {
        var fields: [String: String] = [:]
        for pair in text.split(separator: " ") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        let size = (fields["window"] ?? "").split(separator: "x").compactMap { Double($0) }
        guard let h = fields["h"], let v = fields["v"], let division = fields["division"],
              let occlusions = fields["occlusions"].flatMap(Int.init), let hinge = fields["hinge"],
              let bars = fields["bars"], size.count == 2 else { return nil }
        horizontal = h
        vertical = v
        self.division = division
        self.occlusions = occlusions
        self.hinge = hinge == "yes"
        verticalBars = bars == "vertical"
        window = CGSize(width: size[0], height: size[1])
        raw = text
    }
}

/// Thrown (so XCTest records a failure) when the operator did not set a requested pose in time.
struct PoseNotReached: LocalizedError {
    let name: String
    var errorDescription: String? { "pose \(name) not reached" }
}

/// Base for the Phase 6 Duo rows, run by `scripts/ui-sim.sh [iphone|ipad|both|duo]`. Rows run in Demo Mode with no
/// tailnet and read the posture through the DEBUG `duo.*` elements. XCUITest cannot move the hinge: a row that needs a
/// pose calls `requirePose`, which skips unless UI_POSE_SECS gives someone time to set it in Device Hub.
@MainActor
class DuoUITestCase: PorttyUITestCase {
    /// "Duo" on the iPhone Duo (ui-sim.sh duo), else iPad or iPhone.
    var label: String { env("PORTTY_UI_LABEL") == "duo" ? "Duo" : device }
    var isDuo: Bool { label == "Duo" }

    func reportDuo(_ row: String, _ result: String, _ detail: String) {
        print("PORTTY-UI|\(label)|\(row)|\(result)|\(detail)")
    }

    func launchDemo(_ extra: [String] = []) {
        app.launchArguments = ["-uitest-reset", "-uitest-demo"] + extra
        app.launch()
        XCTAssertTrue(element("duo.arrangement").waitForExistence(timeout: 15), "no duo.arrangement readout")
    }

    /// The readout once the reader has measured the window (the model starts at 0x0).
    func readout(timeout: TimeInterval = 10) -> DuoReadout? {
        readout(timeout: timeout) { $0.window.width > 0 }
    }

    /// Polls the readout every 0.5 s until `until` holds; nil if it never does.
    func readout(timeout: TimeInterval, until: (DuoReadout) -> Bool) -> DuoReadout? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let value = element("duo.inputs").firstMatch.value as? String, let parsed = DuoReadout(value), until(parsed) {
                return parsed
            }
            usleep(500_000)
        } while Date() < deadline
        return nil
    }

    func arrangementMode() -> String {
        element("duo.arrangement").firstMatch.value as? String ?? ""
    }

    func foldFrame() -> CGRect? {
        let fold = element("duo.fold")
        return fold.exists ? fold.frame : nil
    }

    /// The fold once a pose change has finished animating: a band about 40 points thick that spans the window, read
    /// the same twice 0.3 s apart. Mid-rotation reads are transformed (real Duo: (-6.7, 291.5, 538.8, 398.6)).
    func settledFoldFrame(timeout: TimeInterval = 5) -> CGRect? {
        let deadline = Date().addingTimeInterval(timeout)
        var last: CGRect?
        repeat {
            let window = app.windows.firstMatch.frame
            if let f = foldFrame(), abs(min(f.width, f.height) - 40) <= 2,
               (abs(f.minX - window.minX) <= 1 && abs(f.width - window.width) <= 1)
                || (abs(f.minY - window.minY) <= 1 && abs(f.height - window.height) <= 1) {
                if let last, last.equalTo(f) { return f }
                last = f
            } else {
                last = nil
            }
            usleep(300_000)
        } while Date() < deadline
        return nil
    }

    /// The element's frame once two reads 0.3 s apart match (the last read if it never settles).
    func settledFrame(_ element: XCUIElement, timeout: TimeInterval = 5) -> CGRect {
        let deadline = Date().addingTimeInterval(timeout)
        var last = element.frame
        while Date() < deadline {
            usleep(300_000)
            let now = element.frame
            if now.equalTo(last) { return now }
            last = now
        }
        return last
    }

    func occlusionFrames() -> [CGRect] {
        app.descendants(matching: .any).matching(identifier: "duo.occlusion").allElementsBoundByIndex.map(\.frame)
    }

    /// Returns at once when the pose is already there. Otherwise asks the operator for it (a `pose` request that
    /// ui-sim.sh only records) and waits up to PORTTY_UI_POSE_SECS; with 0 the row skips.
    @discardableResult
    func requirePose(_ name: String, until: (DuoReadout) -> Bool) throws -> DuoReadout {
        if let now = readout(timeout: 2, until: until) { return now }
        let secs = TimeInterval(env("PORTTY_UI_POSE_SECS")) ?? 0
        guard secs > 0 else { throw XCTSkip("needs pose \(name): set UI_POSE_SECS") }
        XCTAssertEqual(mac("pose \(name)"), "ok")
        guard let reached = readout(timeout: secs, until: until) else { throw PoseNotReached(name: name) }
        return reached
    }

    /// Fails when the element touches or overlaps the fold (touching edges count: DUO-01 adjacency).
    func assertStrictGap(_ element: XCUIElement, from fold: CGRect, _ what: String) {
        XCTAssertTrue(apart(element.frame, fold), "\(what) \(element.frame) touches or overlaps the fold \(fold)")
    }

    /// Strictly apart: a shared edge counts as touching.
    func apart(_ f: CGRect, _ fold: CGRect) -> Bool {
        f.maxX < fold.minX || f.minX > fold.maxX || f.maxY < fold.minY || f.minY > fold.maxY
    }

    // MARK: Shared row helpers (moved from DuoDisplayUITests and DuoLaptopUITests for the 06-08 rows)

    /// addTypedMac for the Duo: its outer display draws bars vertically (the + is not in the Macs bar), and in every
    /// pose the keyboard can hide the sheet's Add Mac button, so the field's own submit adds it.
    func addMac(_ name: String, session: String) {
        let menu = app.buttons["Add"].firstMatch, plain = app.buttons["Add Mac"].firstMatch
        let deadline = Date().addingTimeInterval(10)
        while !menu.exists && !plain.exists && Date() < deadline { usleep(200_000) }
        if menu.exists {
            // The checklist has its own "Add a Mac": the menu's item is the one nearest the +.
            let near = menu.frame, items = app.buttons.matching(identifier: "Add a Mac"), before = items.count
            menu.tap()
            let opened = Date().addingTimeInterval(5)
            while items.count <= before && Date() < opened { usleep(200_000) }
            let distance = { (e: XCUIElement) in hypot(e.frame.midX - near.midX, e.frame.midY - near.midY) }
            items.allElementsBoundByIndex.min { distance($0) < distance($1) }?.tap()
        } else {
            tapWhenReady(plain)
        }
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Type a Mac name")).firstMatch)
        let field = app.textFields.firstMatch
        tapWhenReady(field)
        // Return runs the same add as the sheet's Add Mac button. That button can sit under the soft keyboard (open
        // pose: 472 vs keyboard top 442) while XCUITest still calls it hittable, so a tap lands on the keyboard.
        field.typeText(name + "\n")
        let listed = sessionRow(session).waitForExistence(timeout: 30)
        if !listed { print(app.debugDescription) }  // the script redacts names from the log
        XCTAssertTrue(listed, "\(session) never listed")
    }

    /// The closed-turned outer display (678x466) lists "shell" below the visible rows, and a list row off screen is
    /// not in the tree yet, so scroll until it is.
    func tapRevealing(_ row: XCUIElement, timeout: TimeInterval = 20) {
        let list = app.collectionViews.firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        // Let the demo Macs load first, so a swipe never scrolls past a row that was about to appear.
        _ = row.waitForExistence(timeout: 5)
        while !row.exists && Date() < deadline {
            if list.exists { list.swipeUp(velocity: .slow) } else { usleep(500_000) }
        }
        tapWhenReady(row)
    }

    /// requirePose, watching for Reconnecting... while it waits. Returns whether it ever appeared.
    func requirePoseWatching(_ name: String, until: (DuoReadout) -> Bool) throws -> Bool {
        let reconnecting = element(labelContains: "Reconnecting...")
        if readout(timeout: 2, until: until) != nil { return reconnecting.exists }
        let secs = TimeInterval(env("PORTTY_UI_POSE_SECS")) ?? 0
        guard secs > 0 else { throw XCTSkip("needs pose \(name): set UI_POSE_SECS") }
        XCTAssertEqual(mac("pose \(name)"), "ok")
        var saw = false
        let deadline = Date().addingTimeInterval(secs)
        while Date() < deadline {
            saw = saw || reconnecting.exists
            if readout(timeout: 0.1, until: until) != nil { return saw || reconnecting.exists }
        }
        throw PoseNotReached(name: name)
    }

    var toggle: XCUIElement { app.switches["settings.laptopMode.toggle"].firstMatch }
    var probe: XCUIElement { element("desktop.inputProbe").firstMatch }

    func menuItem(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'desktop.keyrow')", title)).firstMatch
    }

    func openOptions() {
        tapWhenReady(app.buttons["desktop.options"].firstMatch)
        _ = menuItem("Fit to Screen").waitForExistence(timeout: 5)
    }

    /// Fresh launch with the synthetic fold and dry input, the toggle on, then Demo Mode's desktop Live in laptop mode.
    /// Touches nothing on the stage; the caller checks the probe ("dry input is off") before it does.
    func enterLaptopDesktop(fold: Bool = true) -> [String] {
        launch(reset: true, extra: (fold ? ["-uitest-fold", "horizontal"] : []) + ["-uitest-dry-input"])
        var problems: [String] = []
        openSettings()
        if !setToggle(true) { problems.append("toggle did not turn on") }
        // Demo has no Settings (U-06): the toggle first, then the first-run list's Try Demo Mode.
        closeSettings()
        tapWhenReady(app.buttons["Try Demo Mode"])
        tapWhenReady(app.buttons["Desktop, demo-studio"].firstMatch, timeout: 20)
        // Vertical bars (the Duo's inner display in landscape) drop the principal that holds desktop.status; the stage's
        // value is the same status word.
        let status = element("desktop.status").firstMatch, stage = element("desktop.stage").firstMatch
        let line = { status.exists ? status.label : stage.exists ? "Desktop · \(stage.value as? String ?? "")" : "no status" }
        if !waitFor(15, { line() == "Desktop · Live" }) { problems.append("desktop never Live: \(line())") }
        guard probe.waitForExistence(timeout: 5) else { return problems + ["dry input is off"] }
        // The real Duo rows ask for the pose afterwards.
        if fold, !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        sleep(1)
        return problems
    }

    func openSettings() {
        tapWhenReady(app.navigationBars["Macs"].buttons["Settings"])
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Settings did not open")
    }

    func closeSettings() {
        tapWhenReady(app.buttons["Close Settings"])
        _ = waitForNonExistence(app.navigationBars["Settings"], timeout: 5)
    }

    /// Flips the toggle through its inner switch (the row's centre does not flip an iOS 26 Toggle). Returns the value.
    @discardableResult
    func setToggle(_ on: Bool) -> Bool {
        guard revealToggle() else { return false }
        let want = on ? "1" : "0"
        if (toggle.value as? String) != want { tapWhenReady(toggle.switches.firstMatch) }
        return waitFor { (self.toggle.value as? String) == want }
    }

    /// The Duo's form sheet can end above the iPhone Duo section (landscape book pose, 669 points tall), and the list
    /// loads no row it has not scrolled to: scroll the Settings list (the one holding the font stepper) until it shows.
    func revealToggle() -> Bool {
        if toggle.waitForExistence(timeout: 3) { return true }
        let list = app.collectionViews.containing(.stepper, identifier: nil).firstMatch
        for _ in 0..<4 where list.exists && !toggle.exists { list.swipeUp() }
        return toggle.waitForExistence(timeout: 2)
    }

    func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(200_000)
        }
        return condition()
    }
}
