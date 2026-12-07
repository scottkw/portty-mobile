#if DIAGNOSTICS
import PorttyKit
import SwiftUI
import UIKit

// iPhone Duo spike probe (plan 06-01). Prints one DUO-PROBE line to standard output whenever what the app reads changes:
// regions and hinge come from DuoPostureAdapter, so the spike measures the product read path. Geometry only: it reads
// no HostDirectory, session or credential. Launch with -duo-probe (scripts/duo-probe.sh) or open it from Diagnostics.

@MainActor @Observable
private final class ProbeState {
    var hinge = "pending"  // stays "pending" until the hinge observer's first callback (spike S2)
    var barsVertical = false
    var keyboard = CGRect.zero
    var safe = UIEdgeInsets.zero
    var followsUndocked = false
    var split: CGFloat?
    var line = ""
}

@MainActor
private enum ProbeOutput {
    private static var pass = 0
    private static var last = ""

    static func nextPass() -> Int {
        pass += 1
        return pass
    }

    /// Writes the line unless only the pass counter changed. FileHandle writes are unbuffered, so a redirected stdout
    /// (simctl launch --stdout) gets every line at once.
    static func emit(_ line: String, comparing key: String) {
        guard key != last else { return }
        last = key
        write(line)
    }

    static func write(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

/// Int(_:) traps on NaN, infinity or out-of-range values, and these are OS values the probe exists to show, so a bad
/// one prints as "nan".
func probeNumber(_ value: CGFloat) -> String { Int(exactly: value.rounded()).map(String.init) ?? "nan" }
private func n(_ value: CGFloat) -> String { probeNumber(value) }
private func rect(_ r: CGRect) -> String { "\(n(r.minX)),\(n(r.minY)),\(n(r.width)),\(n(r.height))" }
private func regions(_ list: [DuoRegion], _ kind: DuoRegion.Kind) -> String {
    list.filter { $0.kind == kind }.map { "\(rect($0.frame)),\($0.isActive ? "active" : "inactive")" }
        .joined(separator: ";")
}

struct DuoProbeView: View {
    @State private var probe = ProbeState()
    @Environment(\.horizontalSizeClass) private var h
    @Environment(\.verticalSizeClass) private var v
    @Environment(\.supportsMultipleWindows) private var multi
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TabView {
            Tab("Probe", systemImage: "ruler") {
                NavigationStack { ProbeReadout(probe: probe) }
            }
            Tab("Split sample", systemImage: "sidebar.left") {
                SplitSample(probe: probe)
            }
        }
        .modifier(DuoHingeObserver { probe.hinge = $0.rawValue })
        .background {
            KeyboardGuideReader(followsUndocked: probe.followsUndocked) {
                probe.keyboard = $0
                probe.safe = $1
            }
                .ignoresSafeArea()
        }
        .background {
            GeometryReader { proxy in
                let line = report(proxy)
                Color.clear.onChange(of: line, initial: true) { _, new in probe.line = new }
            }
            .ignoresSafeArea()
        }
        .onChange(of: phase, initial: true) { _, new in ProbeOutput.write("DUO-PROBE|scene=phase:\(new)") }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willConnectNotification)) { _ in
            ProbeOutput.write("DUO-PROBE|scene=connected")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { _ in
            ProbeOutput.write("DUO-PROBE|scene=disconnected")
        }
    }

    /// Runs on every evaluation of the reader body: a layout pass, or a change to anything it reads (the hinge
    /// callback matters most, because Open and Book have the same window size).
    private func report(_ proxy: GeometryProxy) -> String {
        let pass = ProbeOutput.nextPass()
        // The reader fills the window, safe area ignored: a reader inside the safe area does not get the camera
        // occlusion on the outer display (it sits in the trailing inset). So regions are in window coordinates, and
        // the insets come from the UIKit twin (an ignoring reader reports zero).
        let regionList = DuoRegionReading.read(proxy)
        let size = proxy.size
        let safe = probe.safe
        let fields = [
            "window=\(n(size.width))x\(n(size.height))",
            "h=\(h.map { $0 == .regular ? "regular" : "compact" } ?? "nil")",
            "v=\(v.map { $0 == .regular ? "regular" : "compact" } ?? "nil")",
            "safe=\(n(safe.top)),\(n(safe.left)),\(n(safe.bottom)),\(n(safe.right))",
            "hinge=\(probe.hinge)",
            "bars=\(probe.barsVertical ? "vertical" : "horizontal")",
            "multi=\(multi)",
            "div=\(regions(regionList, .division))",
            "occ=\(regions(regionList, .occlusion))",
            "kbd=\(rect(probe.keyboard))",
            "undocked=\(probe.followsUndocked ? "follow" : "ignore")",
            "split=\(probe.split.map(n) ?? "nil")",
        ].joined(separator: "|")
        ProbeOutput.emit("DUO-PROBE|pass=\(pass)|\(fields)", comparing: fields)
        return fields
    }
}

private struct ProbeReadout: View {
    let probe: ProbeState

    var body: some View {
        @Bindable var probe = probe
        List {
            Section {
                ProbeKeyboardField()
                Toggle("Keyboard guide follows undocked keyboard", isOn: $probe.followsUndocked)
            }
            Section("Readout") {
                ForEach(probe.line.split(separator: "|").map(String.init), id: \.self) {
                    Text($0).font(.system(.caption, design: .monospaced))
                }
            }
        }
        .navigationTitle("iPhone Duo Probe")
        .toolbar {
            // A real bar item, so the bar edge reading has something to place (and S9 needs a way to hide the keyboard).
            ToolbarItem {
                Button("Hide Keyboard", systemImage: "keyboard.chevron.compact.down") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
        .background(DuoBarEdgeReader { probe.barsVertical = $0 })
    }
}

/// A stock two-column split view; `split` is the trailing x of its sidebar in window coordinates (spike S5, S6).
private struct SplitSample: View {
    let probe: ProbeState

    var body: some View {
        NavigationSplitView {
            List(["Row one", "Row two", "Row three"], id: \.self) { Text($0) }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxX } action: { probe.split = $0 }
                .navigationTitle("Split sample")
        } detail: {
            Text("Detail")
        }
    }
}

/// The text field that raises the keyboard. -duo-probe-keyboard focuses it without a tap (duo-probe.sh --keyboard).
private struct ProbeKeyboardField: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = "Probe keyboard"
        field.borderStyle = .roundedRect
        if ProcessInfo.processInfo.arguments.contains("-duo-probe-keyboard") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                field.becomeFirstResponder()
            }
        }
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {}
}

/// UIKit twin of the terminal container (GridScrollContainer): a full-window view whose own keyboard layout guide
/// frame, in window coordinates, and the window's safe-area insets are reported on every layout. The tracker pinned
/// to the guide makes every keyboard change re-run this view's layout.
private struct KeyboardGuideReader: UIViewRepresentable {
    let followsUndocked: Bool
    let onKeyboard: (CGRect, UIEdgeInsets) -> Void

    func makeUIView(context: Context) -> KeyboardGuideView { KeyboardGuideView() }

    func updateUIView(_ view: KeyboardGuideView, context: Context) {
        view.onKeyboard = onKeyboard
        view.keyboardLayoutGuide.followsUndockedKeyboard = followsUndocked
    }
}

private final class KeyboardGuideView: UIView {
    var onKeyboard: ((CGRect, UIEdgeInsets) -> Void)?
    private var reported: (CGRect, UIEdgeInsets)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let tracker = UIView()
        tracker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tracker)
        NSLayoutConstraint.activate([
            tracker.leadingAnchor.constraint(equalTo: keyboardLayoutGuide.leadingAnchor),
            tracker.trailingAnchor.constraint(equalTo: keyboardLayoutGuide.trailingAnchor),
            tracker.topAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor),
            tracker.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        report()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        report()
    }

    private func report() {
        guard let window else { return }
        let now = (convert(keyboardLayoutGuide.layoutFrame, to: nil), window.safeAreaInsets)
        if let reported, reported == now { return }  // an unchanged report would re-render SwiftUI and loop
        reported = now
        onKeyboard?(now.0, now.1)
    }
}
#endif
