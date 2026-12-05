import Darwin
import Foundation
import os

/// Launch to live (CONTEXT D-18): from process start to the first output frame of a surface opened at launch. One
/// signpost interval and one log line holding only the number and a fixed kind word (no names, no URLs, SEC-02).
@MainActor
final class LaunchTiming {
    static let shared = LaunchTiming()

    private static let signposter = OSSignposter(subsystem: "app.portty.mobile", category: "launch")
    nonisolated static let log = Logger(subsystem: "app.portty.mobile", category: "launch")

    private let sink: (String) -> Void
    private let processStart: Date
    private var interval: OSSignpostIntervalState?
    private var decided = false
    private var armed = false

    init(processStart: Date = LaunchTiming.processStartTime(),
         sink: @escaping (String) -> Void = { LaunchTiming.log.notice("\($0, privacy: .public)") }) {
        self.processStart = processStart
        self.sink = sink
    }

    /// Top of PorttyApp.init.
    func begin() {
        guard interval == nil else { return }
        interval = Self.signposter.beginInterval("LaunchToLive")
    }

    /// The first window of the process decides: a surface opened at launch (last surface, quick action or restored
    /// window) is measured; a window that opens on the list turns the measurement off for the rest of the run.
    func arm(_ showsSurface: Bool = true) {
        guard !decided else { return }
        decided = true
        armed = showsSurface
    }

    /// Past this the launch surface never went live (Mac gone, session ended): a later surface's frame is no launch.
    static let maxLaunchMs = 60_000

    /// The first output (terminal) or video frame (desktop, plan 04-08). Logs once, only after `arm`.
    func firstFrame(kind: String) {
        guard armed else { return }
        armed = false
        let ms = max(0, Int(Date().timeIntervalSince(processStart) * 1000))
        guard ms <= Self.maxLaunchMs else { return }
        if let interval { Self.signposter.endInterval("LaunchToLive", interval) }
        sink("launch to live \(ms) ms \(kind)")
    }

    /// The kernel's start time for this process, so the time before PorttyApp.init counts too.
    nonisolated static func processStartTime() -> Date {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}
