import XCTest

/// Phase 6 plan 06-05 (DUO-05): the experimental laptop mode for terminals. L0 runs on the iPhone and iPad (no hinge,
/// no setting); the iPad rows use the synthetic horizontal fold (`-uitest-fold horizontal`), which proves the app's
/// arrangement, not a real Duo; L8-L10 need the real propped-up pose (UI_POSE_SECS).
/// Demo Mode has no Settings (UI-SPEC U-06), so the toggle is turned on from a plain launch: rows that change it
/// mid-session use the fake `studio` Mac (`-uitest-scripted`), and the read-only row enters Demo from Settings.
final class DuoLaptopUITests: DuoUITestCase {
    private var detail = ""
    private var toggle: XCUIElement { app.switches["settings.laptopMode.toggle"].firstMatch }
    private var lower: XCUIElement { element("laptop.lower").firstMatch }
    private var controls: XCUIElement { element("laptop.controls").firstMatch }
    private var esc: XCUIElement { element("keybar.escape").firstMatch }
    private var findButtons: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "label == 'Find in Scrollback'")) }

    /// L0 (iPhone, iPad): no hinge reported, so Settings has no iPhone Duo section at all (absent, not disabled).
    func testL0_NoToggleWithoutHinge() throws {
        guard !isDuo else { throw XCTSkip("iPhone and iPad only") }
        launch(reset: true)
        openSettings()
        var problems: [String] = []
        if header.exists { problems.append("iPhone Duo header shown") }
        if toggle.exists { problems.append("laptop toggle shown") }
        shot("duo-l0-settings")
        detail = "settings without a hinge"
        finish("L0", problems)
    }

    /// L1 (iPad, synthetic horizontal fold): off by default; turned on, the terminal sits above the fold and the
    /// controls row and key bar below it, each control once.
    func testL1_LaptopTerminalBelowFold() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptop()
        problems += laptopProblems()
        shot("duo-l1-laptop")
        finish("L1", problems)
    }

    /// L2 (iPad): Show Keyboard from the row; the key bar rides directly on the keyboard and the terminal stays above
    /// both. Records where the keyboard landed (D-15, observed, not built). Skips with a hardware keyboard connected.
    func testL2_KeyboardRidesBelowFold() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptop()
        guard let fold = foldFrame() else { return finish("L2", problems + ["no duo.fold"]) }
        tapWhenReady(controls.buttons["Show Keyboard"])
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 5) else {
            reportDuo("L2", "skip", "hardware keyboard connected in this Simulator")
            throw XCTSkip("hardware keyboard connected in this Simulator")
        }
        sleep(1)
        let kb = keyboard.frame, key = esc.frame, term = terminal("shell").firstMatch.frame
        // The bar is 4 points taller than its keys at each edge. XCUITest's keyboard frame starts at the keys, below
        // the keyboard's rounded top edge (17 points on the iPad 27.2 Simulator, screenshot-checked), so the bar sits
        // on the keyboard when its bottom is at most 20 points above that frame and never below it.
        let barBottom = key.maxY + 4, gap = kb.minY - barBottom
        if !(0...20).contains(gap) { problems.append("key bar bottom \(barBottom) not on the keyboard \(kb)") }
        if term.maxY > min(fold.minY, key.minY - 4) + 1 { problems.append("terminal \(term) under the fold or key bar") }
        let count = app.buttons.matching(identifier: "keybar.escape").count
        if count != 1 { problems.append("\(count) Escape keys") }
        shot("duo-l2-keyboard")
        detail = "keyboard=\(kb) gap=\(gap) fold=\(fold) esc=\(key) terminal=\(term) row=\(controls.exists ? "shown" : "in nav bar")"
        finish("L2", problems)
    }

    /// L3 (iPad, Demo read-only "server"): no key bar and no keyboard control; the row holds Find and Options.
    func testL3_ReadOnlyServer() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        launch(reset: true, extra: ["-uitest-fold", "horizontal"])
        openSettings()
        var problems: [String] = []
        if !setToggle(true) { problems.append("toggle did not turn on") }
        // Demo has no Settings (U-06): the toggle is turned on first, then the first-run list's Try Demo Mode.
        closeSettings()
        tapWhenReady(app.buttons["Try Demo Mode"])
        tapWhenReady(sessionRow("server"), timeout: 20)
        if !waitFor(15, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        // Read-only, the row is the stack's only child and accessibility folds laptop.controls into laptop.lower.
        if !lower.waitForExistence(timeout: 5) { problems.append("no laptop.lower") }
        sleep(1)
        let row = controls.exists ? controls : lower
        if esc.exists { problems.append("key bar shown") }
        if app.buttons["Show Keyboard"].exists || app.buttons["Hide Keyboard"].exists { problems.append("keyboard control shown") }
        for label in ["Find in Scrollback", "Terminal Options"] where row.exists && !row.buttons[label].exists {
            problems.append("no \(label) in the row")
        }
        shot("duo-l3-read-only")
        detail = "row=\(row.exists ? row.frame : .zero) buttons=\(row.exists ? row.buttons.count : 0)"
        finish("L3", problems)
    }

    /// L4 (iPad): Find from the row opens the find bar in the lower region, above the controls row.
    func testL4_FindInLowerStack() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptop()
        tapWhenReady(controls.buttons["Find in Scrollback"])
        let field = app.textFields["Find in scrollback"].firstMatch
        if !field.waitForExistence(timeout: 5) {
            problems.append("no find field")
        } else {
            let f = field.frame, l = lower.frame, c = controls.frame
            if !l.insetBy(dx: -1, dy: -1).contains(f) { problems.append("find field \(f) outside \(l)") }
            if !(f.maxY <= c.minY) { problems.append("find field \(f) not above the row \(c)") }
            if let fold = foldFrame(), !apart(f, fold) { problems.append("find field touches the fold") }
            detail = "field=\(f) lower=\(l) controls=\(c)"
        }
        shot("duo-l4-find")
        tapWhenReady(app.buttons["Close Find"])
        if !waitForNonExistence(field, timeout: 5) { problems.append("find bar did not close") }
        finish("L4", problems)
    }

    /// L5 (iPad): toggle off mid-session gives the standard layout with Find back in the nav bar and the session Live;
    /// toggle on again gives the same laptop layout with every control once (DUO-05 idempotency).
    func testL5_ToggleOnOffOnIsIdempotent() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptop()
        let first = laptopProblems()
        problems += first.map { "first entry: \($0)" }
        let firstControls = controls.frame
        setToggleInSettings(false)
        if !waitFor(5, { self.arrangementMode() == "standard" }) { problems.append("off: arrangement \(arrangementMode())") }
        if controls.exists { problems.append("off: laptop.controls still shown") }
        if !app.navigationBars.buttons["Find in Scrollback"].firstMatch.exists { problems.append("off: Find not in the nav bar") }
        if findButtons.count != 1 { problems.append("off: \(findButtons.count) Find buttons") }
        if !element(labelContains: "· Live").exists { problems.append("off: not Live") }
        setToggleInSettings(true)
        if !waitFor(5, { self.arrangementMode() == "laptop" }) { problems.append("on again: arrangement \(arrangementMode())") }
        problems += laptopProblems().map { "on again: \($0)" }
        let escapes = app.buttons.matching(identifier: "keybar.escape").count
        let rows = app.descendants(matching: .any).matching(identifier: "laptop.controls").count
        if escapes != 1 || rows != 1 { problems.append("on again: \(escapes) Escape keys, \(rows) control rows") }
        if controls.frame != firstControls { problems.append("controls moved \(firstControls) -> \(controls.frame)") }
        if !element(labelContains: "· Live").exists { problems.append("on again: not Live") }
        shot("duo-l5-on-off-on")
        finish("L5", problems)
    }

    /// L6 (iPad): with the toggle off, a horizontal fold and a session open, the terminal stays above the fold band
    /// (UI-SPEC U-06 planner default) and no controls row shows.
    func testL6_ToggleOffConfinesAboveFold() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptop()
        setToggleInSettings(false)
        if !waitFor(5, { self.arrangementMode() == "standard" }) { problems.append("arrangement \(arrangementMode())") }
        let term = terminal("shell").firstMatch.frame
        if let fold = foldFrame() {
            if !(term.maxY < fold.minY) { problems.append("terminal \(term) not above the fold \(fold)") }
            detail = "terminal=\(term) fold=\(fold)"
        } else {
            problems.append("no duo.fold")
        }
        if controls.exists { problems.append("laptop.controls shown with the toggle off") }
        shot("duo-l6-off-confined")
        finish("L6", problems)
    }

    /// L8 (Duo, real laptop pose): the L1 assertions on the real fold, then Show Keyboard and the observed keyboard
    /// frame against the fold (D-15). Fails if laptop mode ends or the terminal or key bar is hidden under the keyboard.
    func testL8_DuoLaptopTerminal() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        var problems = duoLaptopSetup()
        try requirePose("laptop") { $0.division == "horizontal" }
        if !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        problems += laptopProblems()
        shot("duo-l8-laptop")
        let fold = settledFoldFrame() ?? .zero
        if let show = [controls.buttons["Show Keyboard"], app.buttons["Show Keyboard"].firstMatch].first(where: \.exists) {
            show.tap()
        }
        let keyboard = app.keyboards.firstMatch
        if keyboard.waitForExistence(timeout: 5) {
            sleep(1)
            let kb = keyboard.frame, key = esc.frame, term = terminal("shell").firstMatch.frame
            // The real keyboard's top is the fold's top here: the arrangement must not follow it (keyboard rule 1).
            if arrangementMode() != "laptop" { problems.append("keyboard up: arrangement \(arrangementMode())") }
            if !esc.exists { problems.append("keyboard up: no laptop key bar") }
            if esc.exists, key.maxY > kb.minY { problems.append("key bar \(key) under the keyboard \(kb)") }
            if term.maxY > kb.minY { problems.append("terminal \(term) under the keyboard \(kb)") }
            // The frames above detail are from before the keyboard; these are with it up.
            detail += " keyboard=\(kb) esc up=\(key) terminal up=\(term) fold=\(fold) row=\(controls.exists ? "shown" : "in nav bar")"
            shot("duo-l8-keyboard")
        } else {
            detail += " no software keyboard (Hardware Keyboard Simulation on)"
        }
        finish("L8", problems)
    }

    /// L9 (Duo): from laptop mode to flat open: standard at once, Find back in the nav bar, Live, keyboard state kept.
    func testL9_DuoLaptopToFlat() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        var problems = duoLaptopSetup()
        try requirePose("laptop") { $0.division == "horizontal" }
        if !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("never laptop: \(arrangementMode())") }
        // The shown keyboard is the state worth keeping; with Hardware Keyboard Simulation on it stays hidden.
        if let show = [controls.buttons["Show Keyboard"], app.buttons["Show Keyboard"].firstMatch].first(where: \.exists) {
            show.tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
            sleep(1)
        }
        let keyboardBefore = app.keyboards.firstMatch.exists
        try requirePose("open") { $0.division == "inactive" }
        if !waitFor(3, { self.arrangementMode() == "standard" }) { problems.append("arrangement \(arrangementMode())") }
        if !app.navigationBars.buttons["Find in Scrollback"].firstMatch.waitForExistence(timeout: 3) {
            problems.append("Find not in the nav bar")
        }
        if !element(labelContains: "· Live").exists { problems.append("not Live") }
        if app.keyboards.firstMatch.exists != keyboardBefore { problems.append("keyboard \(keyboardBefore) -> \(!keyboardBefore)") }
        shot("duo-l9-flat")
        detail = "keyboard kept=\(keyboardBefore)"
        finish("L9", problems)
    }

    /// L10 (Duo): from laptop mode to book: the book arrangement with the terminal on the trailing page.
    func testL10_DuoLaptopToBook() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        var problems = duoLaptopSetup()
        try requirePose("laptop") { $0.division == "horizontal" }
        if !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("never laptop: \(arrangementMode())") }
        try requirePose("book") { $0.division == "vertical" }
        if !waitFor(5, { self.arrangementMode() == "book" }) { problems.append("arrangement \(arrangementMode())") }
        // The mode flips as the window starts to rotate and the list column slides back: frames read during that
        // animation are transformed, so read the fold and the terminal only once each has settled.
        if let fold = settledFoldFrame() {
            let term = settledFrame(terminal("shell").firstMatch)
            let width = app.windows.firstMatch.frame.width
            if !(term.minX > fold.maxX) { problems.append("terminal \(term) not on the trailing page of \(fold)") }
            // 06-03 F4 measured the book terminal at x 496.7, width 454.3: running past the window is an overflow.
            if term.maxX > width + 1 { problems.append("terminal \(term) runs past the window edge \(width)") }
            detail = "terminal=\(term) fold=\(fold)"
        } else {
            problems.append("fold never settled: \(foldFrame().map { "\($0)" } ?? "none")")
        }
        if controls.exists { problems.append("laptop.controls in book") }
        shot("duo-l10-book")
        finish("L10", problems)
    }

    // MARK: Desktop (plan 06-06)

    private var pad: XCUIElement { element("laptop.pad").firstMatch }
    private var stage: XCUIElement { element("desktop.stage").firstMatch }
    private var probe: XCUIElement { element("desktop.inputProbe").firstMatch }
    private var probeFrames: [String] { (probe.value as? String ?? "").split(separator: " ").map(String.init) }

    /// L11 (iPad, synthetic fold): in laptop mode the demo desktop's stage sits above the fold and a tap on the pad
    /// below it clicks (dry input: the frame is summarised, never sent).
    func testL11_PadTapClicks() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptopDesktop()
        // Safety first: nothing is touched unless dry input is on.
        guard probe.exists else { return finish("L11", problems) }
        guard let fold = foldFrame() else { return finish("L11", problems + ["no duo.fold"]) }
        if !pad.waitForExistence(timeout: 5) { return finish("L11", problems + ["no laptop.pad"]) }
        let p = pad.frame, s = stage.frame
        if !apart(p, fold) || !(p.minY > fold.maxY) { problems.append("pad \(p) not below the fold \(fold)") }
        // The web view spans the stage, fold and pad; the stage region is what lies above the fold.
        if !(s.minY < fold.minY) { problems.append("stage \(s) does not start above the fold \(fold)") }
        let before = probeFrames.count
        pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let clicked = waitFor(3) { self.probeFrames.dropFirst(before).contains { $0.hasPrefix("btn:") } }
        if !clicked { problems.append("no btn frame after the pad tap: \(probeFrames.dropFirst(before).joined(separator: " "))") }
        shot("duo-l11-pad")
        detail = "fold=\(fold) pad=\(p) stage=\(s) frames=\(probeFrames.dropFirst(before).joined(separator: " "))"
        finish("L11", problems)
    }

    /// L12 (iPad, synthetic fold): a tap on the stage region sends nothing and explains once; a second tap inside the
    /// page's 10 s throttle shows no toast.
    func testL12_StageTapExplains() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptopDesktop()
        guard probe.exists else { return finish("L12", problems) }
        guard let fold = foldFrame() else { return finish("L12", problems + ["no duo.fold"]) }
        let toast = element(labelContains: "Use the trackpad below to click.")
        let s = stage.frame
        // The web view spans stage, fold and pad: aim at the middle of the part above the fold.
        let target = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: s.midX, dy: (s.minY + fold.minY) / 2))
        let before = probeFrames.count
        target.tap()
        if !toast.waitForExistence(timeout: 3) { problems.append("no toast after the stage tap") }
        shot("duo-l12-toast")
        let toastFrame = toast.exists ? toast.frame : .zero
        if toast.exists, !(toastFrame.maxY < fold.minY) { problems.append("toast \(toastFrame) not above the fold \(fold)") }
        sleep(2)
        let clicks = { self.probeFrames.dropFirst(before).filter { $0.hasPrefix("btn:") } }
        if !clicks().isEmpty { problems.append("stage tap clicked: \(clicks())") }
        // The toast lives 3 s; a tap after it went (still inside 10 s) must not bring it back.
        if !waitForNonExistence(toast, timeout: 5) { problems.append("toast never went away") }
        target.tap()
        if toast.waitForExistence(timeout: 2) { problems.append("second toast within 10 s") }
        if !clicks().isEmpty { problems.append("second stage tap clicked: \(clicks())") }
        detail = "fold=\(fold) stage=\(s) toast=\(toastFrame) frames=\(probeFrames.dropFirst(before).joined(separator: " "))"
        finish("L12", problems)
    }

    // MARK: Desktop lower region (plan 06-07)

    private var rowEsc: XCUIElement { element("desktop.keyrow.escape").firstMatch }
    private var pinned: XCUIElement { element("desktop.keyrow.hide").firstMatch }
    private var navKeyboardControls: XCUIElementQuery {
        app.navigationBars.buttons.matching(NSPredicate(format: "label IN {'Show Keyboard', 'Hide Keyboard'}"))
    }

    /// L13 (iPad, synthetic fold): the key row sits under the pad inside laptop.lower and sends keys (dry input); its
    /// pinned key raises the keyboard, the row rides on it, and the nav bar holds no keyboard control.
    func testL13_KeyRowUnderPad() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptopDesktop()
        guard probe.exists else { return finish("L13", problems) }
        for (what, e) in [("laptop.lower", lower), ("laptop.pad", pad), ("Esc", rowEsc), ("pinned key", pinned)]
        where !e.waitForExistence(timeout: 5) {
            problems.append("\(what) missing")
        }
        guard problems.isEmpty else {
            print(app.debugDescription)
            return finish("L13", problems)
        }
        let l = lower.frame, p = pad.frame, rest = pinned.frame
        for (what, e) in [("Esc", rowEsc), ("pinned key", pinned)] {
            if !l.insetBy(dx: -1, dy: -1).contains(e.frame) { problems.append("\(what) \(e.frame) outside \(l)") }
            if !(e.frame.minY >= p.maxY) { problems.append("\(what) \(e.frame) not below the pad \(p)") }
        }
        if pinned.label != "Show Keyboard" { problems.append("pinned key reads \(pinned.label)") }
        if navKeyboardControls.count != 0 { problems.append("keyboard control in the nav bar") }
        let before = probeFrames.count
        rowEsc.tap()
        if !waitFor(3, { self.probeFrames.dropFirst(before).contains { $0.hasPrefix("key:Escape") } }) {
            problems.append("no key:Escape after Esc: \(probeFrames.dropFirst(before).joined(separator: " "))")
        }
        detail = "lower=\(l) pad=\(p) esc=\(rowEsc.frame) pinned=\(rest)"
        pinned.tap()
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 5) else {
            reportDuo("L13", "skip", "hardware keyboard connected in this Simulator; \(problems.joined(separator: "; ")) \(detail)")
            throw XCTSkip("hardware keyboard connected in this Simulator")
        }
        sleep(1)
        let kb = keyboard.frame, up = pinned.frame
        // The row is 4 points taller than its keys at each edge. XCUITest's keyboard frame starts at the keys, below the
        // keyboard's rounded top edge (17 points on the iPad 27.2 Simulator, L2), so the row rides on the keyboard when
        // its bottom is at most 20 points above that frame and never below it.
        let gap = kb.minY - (up.maxY + 4)
        if !(0...20).contains(gap) { problems.append("key row bottom \(up.maxY + 4) not on the keyboard \(kb)") }
        if pinned.label != "Hide Keyboard" { problems.append("keyboard up: pinned key reads \(pinned.label)") }
        if navKeyboardControls.count != 0 { problems.append("keyboard up: keyboard control in the nav bar") }
        let rows = app.buttons.matching(identifier: "desktop.keyrow.escape").count
        if rows != 1 { problems.append("\(rows) Esc keys") }
        shot("duo-l13-keyboard")
        pinned.tap()
        if !waitForNonExistence(keyboard, timeout: 5) { problems.append("keyboard did not go") }
        sleep(1)
        if abs(pinned.frame.maxY - rest.maxY) > 2 { problems.append("key row \(pinned.frame) did not return to \(rest)") }
        if pinned.label != "Show Keyboard" { problems.append("keyboard hidden: pinned key reads \(pinned.label)") }
        detail += " keyboard=\(kb) gap=\(gap) pinned up=\(up)"
        finish("L13", problems)
    }

    private func menuItem(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'desktop.keyrow')", title)).firstMatch
    }

    private func openOptions() {
        tapWhenReady(app.buttons["desktop.options"].firstMatch)
        _ = menuItem("Fit to Screen").waitForExistence(timeout: 5)
    }

    /// Fit to Screen is local: choosing it only closes the menu.
    private func closeOptions() {
        let fit = menuItem("Fit to Screen")
        if fit.exists { fit.tap() }
        _ = waitForNonExistence(fit, timeout: 3)
    }

    /// L14 (iPad, synthetic fold): Desktop Options has no Touch section in laptop mode; it is back once the toggle is off.
    func testL14_TouchSectionHiddenInLaptop() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptopFakeDesktop()
        guard probe.exists else { return finish("L14", problems) }
        openOptions()
        if !menuItem("Fit to Screen").exists {
            problems.append("laptop: Desktop Options did not open")
            print(app.debugDescription)
        }
        if !menuItem("View Only").exists { problems.append("laptop: no Mode section") }
        for label in ["Trackpad", "Direct Touch"] where menuItem(label).exists { problems.append("laptop: \(label) shown") }
        shot("duo-l14-options")
        closeOptions()
        setToggleInSettings(false)
        if !waitFor(5, { self.arrangementMode() == "standard" }) { problems.append("off: arrangement \(arrangementMode())") }
        openOptions()
        for label in ["Trackpad", "Direct Touch"] where !menuItem(label).exists { problems.append("off: no \(label)") }
        detail = "touch items back=\(menuItem("Trackpad").exists && menuItem("Direct Touch").exists)"
        closeOptions()
        finish("L14", problems)
    }

    /// L15 (iPad, synthetic fold, Demo): View Only replaces the pad and key row with its message, which takes the taps;
    /// Control brings the pad and key row back.
    func testL15_ViewOnlyMessage() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptopDesktop()
        guard probe.exists else { return finish("L15", problems) }
        let message = element(labelContains: "View Only is on. Switch to Control in Desktop Options to use the trackpad.")
        openOptions()
        tapWhenReady(menuItem("View Only"))
        if !message.waitForExistence(timeout: 5) {
            problems.append("no View Only message")
        } else {
            let m = message.frame, l = lower.frame
            if !l.insetBy(dx: -1, dy: -1).contains(m) { problems.append("message \(m) outside \(l)") }
            if pad.exists { problems.append("laptop.pad shown with the message") }
            if rowEsc.exists { problems.append("key row shown with the message") }
            shot("duo-l15-view-only")
            let before = probeFrames.count
            message.tap()
            sleep(1)
            let clicks = probeFrames.dropFirst(before).filter { $0.hasPrefix("btn:") }
            if !clicks.isEmpty { problems.append("message tap clicked: \(clicks)") }
            detail = "message=\(m) lower=\(l)"
        }
        openOptions()
        tapWhenReady(menuItem("Control"))
        if !pad.waitForExistence(timeout: 5) { problems.append("Control: no laptop.pad") }
        if !rowEsc.waitForExistence(timeout: 5) { problems.append("Control: no Esc") }
        if message.exists { problems.append("Control: message still shown") }
        finish("L15", problems)
    }

    /// L16 (iPad, synthetic fold): turning the toggle off gives the standard arrangement, no pad or lower region, and
    /// the nav bar Keyboard toggle back; the stage leaves laptop's zoom-and-pan-only mode: a stage tap that showed "Use
    /// the trackpad below to click." in laptop mode shows nothing once it ends. The fake desktop has no picture, so no
    /// touch click can reach its probe (DesktopInputUITests P2); the page test offRestores covers the click itself.
    func testL16_LeavingRestoresStage() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        var problems = enterLaptopFakeDesktop()
        guard probe.exists else { return finish("L16", problems) }
        guard let fold = foldFrame() else { return finish("L16", problems + ["no duo.fold"]) }
        if !pad.waitForExistence(timeout: 5) { problems.append("laptop: no laptop.pad") }
        if app.buttons["desktop.keyboard"].firstMatch.exists { problems.append("laptop: nav bar Keyboard toggle shown") }
        let toast = element(labelContains: "Use the trackpad below to click.")
        let s = stage.frame
        // Right of centre and high: clear of the Connecting card.
        let tapStage = { (frame: CGRect) in
            self.app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.minX + frame.width * 0.85, dy: frame.minY + 80)).tap()
        }
        tapStage(s)
        let tappedAt = Date()
        if !toast.waitForExistence(timeout: 3) { problems.append("laptop: stage tap showed no toast") }
        setToggleInSettings(false)
        if !waitFor(5, { self.arrangementMode() == "standard" }) { problems.append("off: arrangement \(arrangementMode())") }
        if !waitForNonExistence(pad, timeout: 3) { problems.append("off: laptop.pad still shown") }
        if lower.exists { problems.append("off: laptop.lower still shown") }
        if !app.buttons["desktop.keyboard"].firstMatch.waitForExistence(timeout: 3) { problems.append("off: no Keyboard toggle") }
        // The sidebar came back for Settings: close it, so the tap lands on the stage.
        let sidebar = app.buttons.matching(NSPredicate(
            format: "identifier == 'ToggleSidebar' OR label IN {'Hide Sidebar'}")).firstMatch
        if stage.frame.minX > 0, sidebar.exists {
            sidebar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            sleep(1)
        }
        // Past the page's 10 s stageTap throttle, so a toast now would mean the stage is still in laptop mode.
        let wait = 11 - Date().timeIntervalSince(tappedAt)
        if wait > 0 { usleep(UInt32(wait * 1_000_000)) }
        let off = settledFrame(stage)
        if !(off.maxY < fold.minY + 1) { problems.append("off: stage \(off) not above the fold \(fold)") }
        tapStage(off)
        if toast.waitForExistence(timeout: 3) { problems.append("off: stage tap still shows the laptop toast") }
        shot("duo-l16-left")
        detail = "laptop stage=\(s) off stage=\(off) fold=\(fold)"
        finish("L16", problems)
    }

    /// L17 (Duo, real propped-up pose): the L11 and L13 assertions on the real fold, then the keyboard frame recorded
    /// against the fold (D-15 observed). Demo Mode with dry input.
    func testL17_DuoLaptopDesktop() throws {
        guard isDuo else { throw XCTSkip("iPhone Duo only") }
        var problems = enterLaptopDesktop(fold: false)
        guard probe.exists else { return finish("L17", problems) }
        try requirePose("laptop") { $0.division == "horizontal" }
        if !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        guard let fold = settledFoldFrame() else { return finish("L17", problems + ["fold never settled"]) }
        for (what, e) in [("laptop.pad", pad), ("laptop.lower", lower), ("Esc", rowEsc), ("pinned key", pinned)]
        where !e.waitForExistence(timeout: 5) {
            problems.append("\(what) missing")
        }
        guard problems.isEmpty else { return finish("L17", problems) }
        let p = pad.frame, l = lower.frame
        if !(p.minY > fold.maxY) { problems.append("pad \(p) not below the fold \(fold)") }
        if !(rowEsc.frame.minY >= p.maxY) || !l.insetBy(dx: -1, dy: -1).contains(rowEsc.frame) {
            problems.append("Esc \(rowEsc.frame) not under the pad \(p) in \(l)")
        }
        var before = probeFrames.count
        pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !waitFor(3, { self.probeFrames.dropFirst(before).contains { $0.hasPrefix("btn:") } }) { problems.append("pad tap sent no btn") }
        before = probeFrames.count
        rowEsc.tap()
        if !waitFor(3, { self.probeFrames.dropFirst(before).contains { $0.hasPrefix("key:Escape") } }) { problems.append("Esc sent no key") }
        shot("duo-l17-laptop")
        detail = "fold=\(fold) pad=\(p) lower=\(l)"
        pinned.tap()
        let keyboard = app.keyboards.firstMatch
        if keyboard.waitForExistence(timeout: 5) {
            sleep(1)
            let kb = keyboard.frame, up = pinned.frame
            if up.maxY > kb.minY { problems.append("key row \(up) under the keyboard \(kb)") }
            if pinned.label != "Hide Keyboard" { problems.append("pinned key reads \(pinned.label)") }
            if arrangementMode() != "laptop" { problems.append("keyboard up: arrangement \(arrangementMode())") }
            detail += " keyboard=\(kb) pinned up=\(up)"
            shot("duo-l17-keyboard")
        } else {
            detail += " no software keyboard (Hardware Keyboard Simulation on)"
        }
        finish("L17", problems)
    }

    /// L18 (iPad, optional): a guest admitted without control (scripted share server, never a real Mac) sees the guest
    /// message in place of the pad and key row.
    func testL18_GuestViewOnlyMessage() throws {
        guard isPad else { throw XCTSkip("iPad only") }
        if env("PORTTY_UI_GUEST_LINKS") == "off" {
            reportDuo("L18", "skip", "built without guest links")
            throw XCTSkip("built without guest links")
        }
        launch(reset: true, extra: [
            "-uitest-fold", "horizontal", "-uitest-fixture", "firstrun-online", "-uitest-guest", "admittedViewOnly",
        ])
        var problems: [String] = []
        openSettings()
        if !setToggle(true) { problems.append("toggle did not turn on") }
        closeSettings()
        app.tapAddMenuItem("Open a Guest Link")
        guard app.navigationBars["Open a Guest Link"].waitForExistence(timeout: 5) else {
            reportDuo("L18", "skip", "the scripted guest connect flow did not open")
            throw XCTSkip("the scripted guest connect flow did not open")
        }
        let field = element("guest.field")
        tapWhenReady(field)
        field.typeText("https://my-mac.tailnet.ts.net:7444/desktop/guest/?cap=uitest-token-1")
        tapWhenReady(app.buttons["Check Link"])
        tapWhenReady(app.buttons["Connect"])
        if !stage.waitForExistence(timeout: 10) { problems.append("guest desktop did not open") }
        if !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        let message = element(labelContains: "View only. Ask the person at the Mac to allow control.")
        if !message.waitForExistence(timeout: 10) {
            problems.append("no guest message")
        } else if !lower.frame.insetBy(dx: -1, dy: -1).contains(message.frame) {
            problems.append("message \(message.frame) outside \(lower.frame)")
        }
        if rowEsc.exists { problems.append("Esc shown for a guest without control") }
        shot("duo-l18-guest")
        detail = "message=\(message.exists ? message.frame : .zero)"
        finish("L18", problems)
    }

    /// L14 and L16 turn the toggle off mid-session, which Demo Mode cannot (no Settings, U-06): they use the fake
    /// desktop Mac of DesktopInputUITests with dry input instead (a scripted server, never a real Mac). It stays
    /// Connecting, so its pad and key row are disabled.
    private static let desktopMac = "imac-in-the-kitchen-with-a-long-name-for-text-checks"

    private func enterLaptopFakeDesktop() -> [String] {
        launch(reset: true, extra: ["-uitest-scripted", "-uitest-fold", "horizontal", "-uitest-dry-input"])
        var problems: [String] = []
        openSettings()
        if !setToggle(true) { problems.append("toggle did not turn on") }
        closeSettings()
        let row = app.buttons["Desktop, \(Self.desktopMac)"].firstMatch
        addFakeMac("\(Self.desktopMac).example", until: row)
        tapWhenReady(row, timeout: 20)
        guard probe.waitForExistence(timeout: 10) else { return problems + ["dry input is off"] }
        // The toolbar is rebuilt when the hello lands (Show, Send Keys, Clipboard join it): a tap during that misses.
        if !app.buttons["desktop.sendKeys"].firstMatch.waitForExistence(timeout: 10) { problems.append("no hello: toolbar unsettled") }
        if !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        sleep(1)
        return problems
    }

    /// Fresh launch with the synthetic fold and dry input, the toggle on, then Demo Mode's desktop Live in laptop mode.
    /// Touches nothing on the stage; the caller checks the probe ("dry input is off") before it does.
    private func enterLaptopDesktop(fold: Bool = true) -> [String] {
        launch(reset: true, extra: (fold ? ["-uitest-fold", "horizontal"] : []) + ["-uitest-dry-input"])
        var problems: [String] = []
        openSettings()
        if !setToggle(true) { problems.append("toggle did not turn on") }
        // Demo has no Settings (U-06): the toggle first, then the first-run list's Try Demo Mode.
        closeSettings()
        tapWhenReady(app.buttons["Try Demo Mode"])
        tapWhenReady(app.buttons["Desktop, demo-studio"].firstMatch, timeout: 20)
        let status = element("desktop.status").firstMatch
        if !waitFor(15, { status.exists && status.label == "Desktop · Live" }) {
            problems.append("desktop never Live: \(status.exists ? status.label : "no status")")
        }
        guard probe.waitForExistence(timeout: 5) else { return problems + ["dry input is off"] }
        // The real Duo rows ask for the pose afterwards.
        if fold, !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        sleep(1)
        return problems
    }

    // MARK: Helpers

    /// The Duo rows' start: the toggle on in Settings (the Duo reports a hinge), studio added, "shell" Live.
    private func duoLaptopSetup() -> [String] {
        launch(reset: true, extra: ["-uitest-scripted"])
        var problems: [String] = []
        openSettings()
        if !setToggle(true) {
            problems.append("toggle did not turn on")
            print(app.debugDescription)
        }
        closeSettings()
        addStudio()
        openShell()
        return problems
    }

    /// Settings from a session: laptop mode shows the detail alone, so the sidebar (with the gear) comes back first.
    private func setToggleInSettings(_ on: Bool) {
        let gear = app.navigationBars["Macs"].buttons["Settings"]
        if !gear.exists {
            let sidebar = app.buttons.matching(NSPredicate(
                format: "identifier == 'ToggleSidebar' OR label IN {'Show Sidebar'}")).firstMatch
            XCTAssertTrue(sidebar.waitForExistence(timeout: 5), "no Show Sidebar")
            // A coordinate tap: iOS 26 glass toolbar buttons give no hit point (isHittable false).
            sidebar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        openSettings()
        if !setToggle(on) { XCTFail("toggle did not turn \(on ? "on" : "off")") }
        closeSettings()
    }

    private var header: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label ==[c] 'iPhone Duo'")).firstMatch
    }

    private func openSettings() {
        tapWhenReady(app.navigationBars["Macs"].buttons["Settings"])
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "Settings did not open")
    }

    private func closeSettings() {
        tapWhenReady(app.buttons["Close Settings"])
        _ = waitForNonExistence(app.navigationBars["Settings"], timeout: 5)
    }

    /// Flips the toggle through its inner switch (the row's centre does not flip an iOS 26 Toggle). Returns the value.
    @discardableResult
    private func setToggle(_ on: Bool) -> Bool {
        guard revealToggle() else { return false }
        let want = on ? "1" : "0"
        if (toggle.value as? String) != want { tapWhenReady(toggle.switches.firstMatch) }
        return waitFor { (self.toggle.value as? String) == want }
    }

    /// The Duo's form sheet can end above the iPhone Duo section (landscape book pose, 669 points tall), and the list
    /// loads no row it has not scrolled to: scroll the Settings list (the one holding the font stepper) until it shows.
    private func revealToggle() -> Bool {
        if toggle.waitForExistence(timeout: 3) { return true }
        let list = app.collectionViews.containing(.stepper, identifier: nil).firstMatch
        for _ in 0..<4 where list.exists && !toggle.exists { list.swipeUp() }
        return toggle.waitForExistence(timeout: 2)
    }

    /// Fresh launch with the synthetic fold, the toggle checked off and turned on in Settings, the fake studio Mac added
    /// and its writable "shell" Live. Returns problems found on the way.
    private func enterLaptop() -> [String] {
        launch(reset: true, extra: ["-uitest-scripted", "-uitest-fold", "horizontal"])
        var problems: [String] = []
        openSettings()
        if !revealToggle() { return problems + ["no laptop toggle"] }
        if !header.exists { problems.append("no iPhone Duo header") }
        if (toggle.value as? String) != "0" { problems.append("toggle not off by default (\(toggle.value ?? "-"))") }
        if !setToggle(true) { problems.append("toggle did not turn on") }
        closeSettings()
        addStudio()
        openShell()
        if !waitFor(10, { self.arrangementMode() == "laptop" }) { problems.append("arrangement \(arrangementMode())") }
        return problems
    }

    /// The fake studio Mac by name.
    private func addStudio() {
        addFakeMac("studio.example", until: sessionRow("shell"))
    }

    /// A fake Mac by name; Return submits (the sheet's button can sit under the keyboard).
    private func addFakeMac(_ name: String, until row: XCUIElement) {
        app.openAddMacs()
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Type a Mac name")).firstMatch)
        let field = app.textFields.firstMatch
        tapWhenReady(field)
        field.typeText("\(name)\n")
        XCTAssertTrue(row.waitForExistence(timeout: 30), "\(name) never listed")
    }

    /// Opens "shell" and waits for Live; hides a software keyboard so the lower region shows its resting layout.
    private func openShell() {
        tapWhenReady(sessionRow("shell"), timeout: 20)
        XCTAssertTrue(element(labelContains: "· Live").waitForExistence(timeout: 20), "shell never Live")
        sleep(1)
        if app.keyboards.firstMatch.exists, element("keybar.hide").exists { element("keybar.hide").tap() }
    }

    /// The L1 geometry: terminal above the fold, controls row and key bar below it inside laptop.lower, Find once.
    private func laptopProblems() -> [String] {
        var problems: [String] = []
        guard let fold = settledFoldFrame() else { return ["fold never settled: \(foldFrame().map { "\($0)" } ?? "none")"] }
        let terminal = terminal("shell").firstMatch
        for (what, e) in [("laptop.lower", lower), ("laptop.controls", controls), ("keybar.escape", esc), ("terminal", terminal)]
        where !e.waitForExistence(timeout: 5) {
            problems.append("\(what) missing")
        }
        guard problems.isEmpty else {
            print(app.debugDescription)
            return problems
        }
        _ = settledFrame(terminal)
        if !lower.frame.insetBy(dx: -1, dy: -1).contains(esc.frame) { problems.append("keybar.escape \(esc.frame) outside \(lower.frame)") }
        for (what, e) in [("terminal", terminal), ("laptop.controls", controls), ("keybar.escape", esc), ("laptop.lower", lower)]
        where !apart(e.frame, fold) {
            problems.append("\(what) \(e.frame) touches the fold \(fold)")
        }
        if !(terminal.frame.maxY < fold.minY) { problems.append("terminal \(terminal.frame) not above the fold \(fold)") }
        if !(lower.frame.minY > fold.maxY) { problems.append("laptop.lower \(lower.frame) not below the fold \(fold)") }
        if findButtons.count != 1 { problems.append("\(findButtons.count) Find in Scrollback buttons") }
        detail = "fold=\(fold) terminal=\(terminal.frame) controls=\(controls.frame) esc=\(esc.frame) lower=\(lower.frame)"
        return problems
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(200_000)
        }
        return condition()
    }

    private func finish(_ row: String, _ problems: [String]) {
        reportDuo(row, problems.isEmpty ? "pass" : "fail",
                  problems.isEmpty ? "\(arrangementMode()) \(detail)" : (problems + [detail]).joined(separator: "; "))
        XCTAssertTrue(problems.isEmpty, problems.joined(separator: "; "))
    }
}
