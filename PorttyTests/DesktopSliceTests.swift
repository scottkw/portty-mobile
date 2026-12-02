import Foundation
import PorttyKit
import Synchronization
import Testing
import UIKit
@testable import Portty

private final class Texts: Sendable {
    private let store = Mutex<[String]>([])
    var all: [String] { store.withLock { $0 } }
    func append(_ text: String) { store.withLock { $0.append(text) } }
}

private final class BundleToken {}

/// The bundled viewer in the app's web view, joined to the native relay (DESK-01, DESK-13). The scripted tests run
/// the real page against a fake Mac. The live test runs it against a real Mac: the page sends only the viewer hello
/// and its offer, never any input, and no Mac setting changes.
@MainActor
@Suite("DesktopSliceTests")
struct DesktopSliceTests {
    private static let cap = "SCRIPTED-DESKTOP-CAP-5d19"

    private nonisolated static func frameType(_ message: WireMessage) -> String? {
        guard case .text(let text) = message,
              let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        else { return nil }
        return object["type"] as? String
    }

    /// One server line of mac-v2.0.1/signal-v1.jsonl, as wire text.
    private static func fixtureFrame(_ name: String) throws -> String {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "signal-v1", withExtension: "jsonl"))
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            guard object["name"] as? String == name, let wire = object["wire"] else { continue }
            return String(decoding: try JSONSerialization.data(withJSONObject: wire, options: [.sortedKeys]), as: UTF8.self)
        }
        Issue.record("no \(name) line in signal-v1.jsonl")
        return ""
    }

    /// The own-account opening: the viewer's hello, the Mac's hello, then the viewer's offer (recorded as received).
    private static func scriptedModel(macReceived: Texts) throws -> DesktopSessionModel {
        let script = MacScript(
            probe: MacProbe(sessions: [], desktopAlways: true),
            sessionCaps: [:],
            desktopCap: cap,
            terminal: [],
            desktop: [
                .expectClient("hello", { frameType($0) == "hello" }),
                .server(.text(try fixtureFrame("hello-server"))),
                .expectClient("offer", { message in
                    if case .text(let text) = message { macReceived.append(text) }
                    return frameType(message) == "offer"
                }),
            ])
        return DesktopSessionModel(host: try MacHost("mac.example.invalid"), backend: ScriptedMacBackend(script: script))
    }

    /// The page needs a window to lay out and play video.
    private static func show(_ host: ViewerWebHost) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        host.webView.frame = window.bounds
        window.addSubview(host.webView)
        window.makeKeyAndVisible()
        return window
    }

    private func wait(_ timeout: Duration, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @Test func scriptedRoundTrip() async throws {
        let macReceived = Texts()
        let model = try Self.scriptedModel(macReceived: macReceived)
        let pageSent = Texts()
        model.onPageMessage = { if case .signalSend(_, let frame) = $0 { pageSent.append(frame) } }
        let host = ViewerWebHost(model: model)
        let window = try Self.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }

        // The offer only follows the Mac's hello, so it arriving proves the hello reached the page.
        #expect(await wait(.seconds(10)) { !macReceived.all.isEmpty })
        let offer = try #require(macReceived.all.first)
        // The page's frame after its hello, byte for byte.
        #expect(pageSent.all.dropFirst().first == offer)
        #expect(model.status != .connecting)
        await model.stop()
    }

    @Test func capNeverEntersPage() async throws {
        let macReceived = Texts()
        let model = try Self.scriptedModel(macReceived: macReceived)
        let host = ViewerWebHost(model: model)
        let posted = Texts()
        let deliver = model.post
        model.post = { json in
            posted.append(json)
            deliver(json)
        }
        let window = try Self.show(host)
        defer {
            host.tearDown()
            window.isHidden = true
        }

        #expect(await wait(.seconds(10)) { !macReceived.all.isEmpty })
        // init, opened and the Mac's hello at least.
        #expect(posted.all.count >= 3)
        for json in posted.all {
            #expect(!json.contains(Self.cap))
            #expect(!json.contains("cap="))
            #expect(!json.contains("http"))
            #expect(!json.contains("wss:"))
            #expect(!json.contains("example.invalid"))
        }
        await model.stop()
    }

    /// iOS can refuse the page's play() (Low Power Mode), which leaves the stage on Connecting while frames decode.
    /// Native answers with the play command: its call into the page is the user gesture WebKit wants.
    @Test func refusedPlayGetsPlayCommand() async throws {
        let model = try Self.scriptedModel(macReceived: Texts())
        let posted = Texts()
        model.post = { posted.append($0) }
        _ = await model.handle(#"{"v":1,"t":"event","e":"needsPlay","d":{}}"#)
        #expect(posted.all == [#"{"c":"play","t":"cmd","v":1}"#])
    }

    /// A cached desktop-on Mac that now refuses the connection maps to Nothing shared, so its flag must not survive.
    @Test func desktopRowRefusalHidesCachedDesktop() async throws {
        let cache = HostDirectoryTests.tempCache()
        try cache.save(HostCache(refreshedAt: nil, hosts: [HostDirectoryTests.record("mac.example.invalid", .typed, .ready)]))
        let macs = FakeMacs()
        macs["mac.example.invalid"] = .failure(.unreachable(.refused))
        let directory = HostDirectoryTests.make(macs, cache: cache)
        let cached = try #require(directory.entries.first)
        #expect(cached.desktopAlways)
        // While checking, the cached state never shows the row.
        #expect(!DesktopRowRule.isVisible(resolvedState: cached.isChecking ? nil : cached.state, desktopAlways: cached.desktopAlways))

        await directory.refresh()
        let entry = try #require(directory.entries.first)
        #expect(entry.phase == .resolved(.nothingShared))
        #expect(!entry.desktopAlways)
        #expect(!DesktopRowRule.isVisible(resolvedState: entry.state, desktopAlways: entry.desktopAlways))
    }

    /// The Desktop row's whole path against a real Mac: a fresh probe shows the row, then the screen's model and web
    /// host get the live picture. Views only: the page sends its hello and offer, never input.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PORTTY_TEST_HOST"] != nil))
    func liveDesktopRowOpensLiveScreen() async throws {
        let name = try #require(ProcessInfo.processInfo.environment["PORTTY_TEST_HOST"])
        // Typed-only directory with live backends: no Keychain read and no write to the app's host cache.
        let directory = HostDirectory(makeBackend: { LiveMacBackend(host: $0) })
        try directory.addTyped(name)
        await directory.refresh()
        let entry = try #require(directory.entries.first)
        #expect(!entry.isChecking)
        #expect(DesktopRowRule.isVisible(resolvedState: entry.state, desktopAlways: entry.desktopAlways))

        let model = DesktopScreen.makeModel(host: entry.host, directory: directory)
        let host = ViewerWebHost(model: model)
        let window = try Self.show(host)
        let started = ContinuousClock.now
        _ = await wait(.seconds(30)) { model.hasPicture }
        print("ROW picture=\(model.hasPicture) after=\(ContinuousClock.now - started) frames=\(model.probe?.frames ?? 0)")
        await model.stop()
        host.tearDown()
        window.isHidden = true
        #expect(model.hasPicture)
    }

    /// Runs only against a real Mac with the desktop available: set PORTTY_TEST_HOST to its MagicDNS name.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PORTTY_TEST_HOST"] != nil))
    func liveBundledViewerShowsPicture() async throws {
        let name = try #require(ProcessInfo.processInfo.environment["PORTTY_TEST_HOST"])
        let mac = try MacHost(name)
        let model = DesktopSessionModel(host: mac, backend: LiveMacBackend(host: mac))
        // Types and page statuses only: SDP and frame bodies carry addresses.
        let trace = Texts()
        model.onPageMessage = { message in
            switch message {
            case .signalSend(_, let frame): trace.append("page:\(Self.frameType(.text(frame)) ?? "?")")
            case .event("status", let json): trace.append("status:\(json)")
            default: break
            }
        }
        let host = ViewerWebHost(model: model)
        let deliver = model.post
        model.post = { json in
            let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
            switch object?["k"] as? String {
            case "frame": trace.append("mac:\(Self.frameType(.text(object?["text"] as? String ?? "")) ?? "?")")
            case "close": trace.append("close:\(object?["code"] ?? "?")")
            default: break
            }
            deliver(json)
        }
        let window = try Self.show(host)

        _ = await wait(.seconds(30)) { (model.probe?.frames ?? 0) > 0 && model.hasPicture }
        let probe = model.probe
        // No host name in the line.
        print("PROBE secure=\(probe?.secure ?? false) rtc=\(probe?.rtc == true ? "function" : "undefined") h264=\(probe?.h264 ?? false) frames=\(probe?.frames ?? 0)")
        print("TRACE \(trace.all.joined(separator: " "))")
        await model.stop()
        host.tearDown()
        window.isHidden = true
        #expect(model.hasPicture)
    }
}
