#if DEBUG
import Foundation
import PorttyKit
import Synchronization

/// Fake Macs for the layout UI tests (`-uitest-scripted`, Debug builds only; AccessibilityLayoutUITests via
/// scripts/ui-sim.sh). Names are under the reserved .example domain, so no real host reaches a screenshot. The
/// credential lives in memory and Tailscale "accepts" anything; there is no cache file and no Keychain write.
@MainActor
enum UITestMacs {
    static func directory() -> HostDirectory {
        HostDirectory(
            makeBackend: backend(for:),
            credentialStore: InMemoryCredentialStore(),
            cacheFile: nil,
            makeDirectory: { credential in
                // An API key 5 days from expiry, so the host list shows the key banner with Replace Key.
                let expiry: Date? = if case .apiKey = credential { Date().addingTimeInterval(5 * 86_400 + 3_600) } else { nil }
                return ScriptedTailscaleDirectory(devicesResult: .success([]), expiry: expiry)
            },
            tailscaleInterfaceUp: { true },
            now: Date.init,
            calendar: .current
        )
    }

    static func backend(for host: MacHost) -> any MacBackend {
        switch host.displayName {
        case "studio": Studio(scripted: ScriptedMacBackend(script: ready))
        case desktopMac: ScriptedMacBackend(script: desktopOnly)
        case "attic": ScriptedMacBackend(script: unsharesWhileOpen)
        case "porch": Studio(scripted: ScriptedMacBackend(script: dropsOnce), refuses: inOutage)
        case "mini": ScriptedMacBackend(script: MacScript(probe: MacProbe(sessions: [], desktopAlways: false),
                                                          sessionCaps: [:], desktopCap: nil, terminal: [], desktop: []))
        default: LiveMacBackend(host: host)  // a .example name never resolves: Can't reach
        }
    }

    static let longSession = "claude-code-refactoring-the-relay-reconnect-state-machine"
    /// A desktop-only fake Mac whose long name tests the Connecting card's wrap (AccessibilityLayoutUITests).
    static let desktopMac = "imac-in-the-kitchen-with-a-long-name-for-text-checks"

    /// Answers the page's hello with the control right, then takes every later frame without a word: the screen stays
    /// on Connecting (no picture ever comes) in Control, so the Keyboard toggle and key row show.
    private static let desktopOnly = MacScript(
        probe: MacProbe(sessions: [], desktopAlways: true),
        sessionCaps: [:],
        desktopCap: "UITEST-DESKTOP-CAP",
        terminal: [],
        desktop: [
            .expectClient("hello", { _ in true }),
            .server(.text(#"{"type":"hello","v":1,"viewer":"0123456789abcdef","caps":{"video":1,"input":1},"rights":{"control":true,"clipboard":true,"surface":true},"version":"scripted"}"#)),
        ] + (0..<5_000).map { _ in ScriptStep.expectClient("any", { _ in true }) }
    )

    private static let ready = MacScript(
        probe: MacProbe(sessions: [
            SessionMeta(id: "long", name: longSession, status: "running", url: "https://studio.example:7444/sessions/long"),
            SessionMeta(id: "shell", name: "shell", status: "running", url: "https://studio.example:7444/sessions/shell"),
        ], desktopAlways: true),
        sessionCaps: ["long": "UITEST-CAP-LONG", "shell": "UITEST-CAP-SHELL"],
        desktopCap: nil,
        terminal: [
            .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),  // host grid 80 x 24
            .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
            .server(.binary(Data([0x01]) + Data("studio$ ".utf8))),
            .server(.binary(Data([0x20]) + Data(#"{"offset":8}"#.utf8))),  // replay complete: the session goes Live
        ] + (0..<5_000).map { _ in
            // Any key, ping or size report gets a pong, so the session stays Live while the test types. A grid claim
            // fails the connection and studio refuses every later dial, so the screen stays on Reconnecting...
            // (WorkspaceUITests W3: a resize never claims).
            ScriptStep.respond("no grid claim", answer)
        },
        desktop: []
    )

    private nonisolated static let typedLine = TypedLine()
    /// Set by a grid claim. The scripted redial would reopen in about 1 s (the first backoff), a flash XCUITest missed.
    private nonisolated static let claimed = Atomic(false)

    /// The `ready` script, except that every dial after a grid claim (or while `refuses` says so) fails with a
    /// retryable error.
    private struct Studio: MacBackend {
        let scripted: ScriptedMacBackend
        var refuses: @Sendable () -> Bool = { claimed.load(ordering: .relaxed) }

        func openTerminal(sessionID: String, cap: Capability, resume: UInt64?) async throws -> any WireConnection {
            guard !refuses() else { throw MacBackendError.unreachable(.connectionLost) }
            return try await scripted.openTerminal(sessionID: sessionID, cap: cap, resume: resume)
        }

        func probe() async throws -> MacProbe { try await scripted.probe() }
        func mintSessionCap(sessionID: String) async throws -> Capability {
            try await scripted.mintSessionCap(sessionID: sessionID)
        }
        func mintDesktopCap() async throws -> Capability { try await scripted.mintDesktopCap() }
        func openDesktopSignal(cap: Capability) async throws -> any WireConnection {
            try await scripted.openDesktopSignal(cap: cap)
        }
        func sessionInfo(sessionID: String, cap: Capability) async throws -> SessionInfo {
            try await scripted.sessionInfo(sessionID: sessionID, cap: cap)
        }
        func pluginConfig(cap: Capability) async throws -> TerminalFont? { try await scripted.pluginConfig(cap: cap) }
    }

    private nonisolated static func answer(_ message: WireMessage) -> [WireMessage]? {
        guard !isClaim(message) else {
            claimed.store(true, ordering: .relaxed)
            return nil
        }
        var replies = [WireMessage.binary(Data([0x04]))]
        if case .binary(let data) = message, data.first == 0x10, let output = typedLine.typed(data.dropFirst()) {
            replies.append(.binary(Data([0x01]) + output))
        }
        return replies
    }

    /// porch: the `ready` session, except that the first key typed fails the connection like a Wi-Fi drop and every
    /// dial in the next 6 s fails, so the Reconnecting banner shows (after 3 s) and then Back online
    /// (DeviceSimUITests I2). Pings and size reports are answered as usual.
    private static var dropsOnce: MacScript {
        var script = ready
        script.terminal = Array(ready.terminal.prefix(4)) + (0..<5_000).map { _ in ScriptStep.respond("drop once", dropAnswer) }
        return script
    }

    private nonisolated static let droppedAt = Mutex<ContinuousClock.Instant?>(nil)

    private nonisolated static func dropAnswer(_ message: WireMessage) -> [WireMessage]? {
        guard case .binary(let data) = message, data.first == 0x10 else { return answer(message) }
        let drop = droppedAt.withLock { at in
            guard at == nil else { return false }
            at = .now
            return true
        }
        return drop ? nil : answer(message)
    }

    private nonisolated static func inOutage() -> Bool {
        droppedAt.withLock { at in at.map { .now - $0 < .seconds(6) } ?? false }
    }

    /// Goes Live, then the first frame from the app (a ping or size report) is answered like a Mac whose user turned
    /// sharing off: the screen shows Sharing was turned off (WorkspaceUITests W4).
    private static let unsharesWhileOpen = MacScript(
        probe: MacProbe(sessions: [
            SessionMeta(id: "tools", name: "tools", status: "running", url: "https://attic.example:7444/sessions/tools"),
        ], desktopAlways: false),
        sessionCaps: ["tools": "UITEST-CAP-TOOLS"],
        desktopCap: nil,
        terminal: [
            .server(.binary(Data([0x02, 0x00, 0x50, 0x00, 0x18]))),
            .server(.binary(Data([0x20]) + Data(#"{"replay":"full"}"#.utf8))),
            .server(.binary(Data([0x01]) + Data("attic$ ".utf8))),
            .server(.binary(Data([0x20]) + Data(#"{"offset":7}"#.utf8))),
            .expectClient("any", { _ in true }),
            .close(code: 1000, reason: "share stopped"),
        ],
        desktop: []
    )

    /// The typed line of the fake shell: on Return, `printf '...'` prints its text with \a, \e and \\ expanded, so
    /// ActivityUITests can ring the bell and send OSC 9 the way a real shell would. `cat > /tmp/pmkeys.bin` records
    /// every later key (Return as LF, as a tty does) until Ctrl+D writes the file the `keys` Mac request reads
    /// (HardwareKeyUITests K1); the Simulator shares this Mac's /tmp.
    private final class TypedLine: Sendable {
        private struct State {
            var line: [UInt8] = []
            var capture: [UInt8]?
        }

        private static let keysPath = "/tmp/pmkeys.bin"
        private let state = Mutex(State())

        func typed(_ typed: Data) -> Data? {
            state.withLock { state -> Data? in
                if var capture = state.capture {
                    for byte in typed {
                        if byte == 0x04 {
                            try? Data(capture).write(to: URL(fileURLWithPath: Self.keysPath))
                            state.capture = nil
                            return nil
                        }
                        capture.append(byte == 0x0d ? 0x0a : byte)
                    }
                    state.capture = capture
                    return nil
                }
                state.line.append(contentsOf: typed)
                guard let end = state.line.firstIndex(where: { $0 == 0x0d || $0 == 0x0a }) else { return nil }
                let line = String(decoding: state.line[..<end], as: UTF8.self)
                state.line.removeAll()
                if line == "cat > \(Self.keysPath)" {
                    state.capture = []
                    return nil
                }
                guard line.lowercased().hasPrefix("printf ") else { return nil }
                // The keyboard may type smart quotes.
                let text = line.dropFirst(7).trimmingCharacters(in: CharacterSet(charactersIn: " '\"\u{2018}\u{2019}\u{201C}\u{201D}"))
                var out = [UInt8]()
                var escaped = false
                for byte in text.utf8 {
                    if escaped {
                        out.append(byte == UInt8(ascii: "a") ? 0x07 : byte == UInt8(ascii: "e") ? 0x1b : byte)
                        escaped = false
                    } else if byte == UInt8(ascii: "\\") {
                        escaped = true
                    } else {
                        out.append(byte)
                    }
                }
                return Data(out)
            }
        }
    }

    /// Resize2 (0x11) with bit 0 of the flags byte: the viewer takes the Mac's grid.
    private nonisolated static func isClaim(_ message: WireMessage) -> Bool {
        guard case .binary(let data) = message, data.first == 0x11, data.count >= 6 else { return false }
        return data[data.startIndex + 5] & 0x01 != 0
    }
}

/// A Home Screen quick action launches the app with no arguments, so a UI test launch with `-uitest-sticky` keeps
/// its test arguments (`-uitest-scripted`, `-uitest-biometrics`) for those launches. This launch's own arguments come
/// first and win; the next `-uitest-reset` clears the kept ones with the rest of the defaults.
enum UITestArguments {
    private static let key = "uitest.stickyArguments"

    static func current() -> [String] {
        let arguments = ProcessInfo.processInfo.arguments
        guard !arguments.contains("-uitest-sticky") else {
            UserDefaults.standard.set(arguments.dropFirst().filter { $0 != "-uitest-sticky" && $0 != "-uitest-reset" }, forKey: key)
            return arguments
        }
        return arguments + (UserDefaults.standard.stringArray(forKey: key) ?? [])
    }
}
#endif
