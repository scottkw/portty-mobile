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
}
