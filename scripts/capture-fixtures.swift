// Records live Portty terminal and desktop-signalling frames from this Mac for PorttyKit's fixtures.
//
//   swift scripts/capture-fixtures.swift capture FQDN
//   swift scripts/capture-fixtures.swift verify-redaction FILE...
//   swift scripts/capture-fixtures.swift grid FQDN portty-mobile-spike
//   swift scripts/capture-fixtures.swift claim FQDN portty-mobile-spike COLS ROWS
//
// Foundation only; it cannot import PorttyKit. Capture touches only the throwaway session
// "portty-mobile-capture" (recreated on every run so the Mac's offset model starts from a clean ring).
// Capabilities, URLs and the sessions-meta response stay in memory and are never written.
// Redaction is same-length (runs of x) over the concatenated output payloads, so every frame length
// and therefore every resume offset stays valid. Line formats are documented in 01-05-PLAN.md.

import Foundation

let porttyPath = "/usr/local/bin/portty"
let captureSession = "portty-mobile-capture"
let port = 7444

// MARK: - Small helpers

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

func hexString(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

func hexData(_ text: String) -> Data? {
    // UInt8(_:radix:) also accepts a leading "+" or "-", so check for ASCII hex digits first (WR-08).
    guard text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46) }), text.count.isMultiple(of: 2) else { return nil }
    var bytes: [UInt8] = []
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
        bytes.append(byte)
        index = next
    }
    return Data(bytes)
}

func jsonString(_ text: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    guard let data = try? encoder.encode([text]), let array = String(data: data, encoding: .utf8) else {
        stop("could not JSON-encode a string")
    }
    return String(array.dropFirst().dropLast())
}

@discardableResult
func runPortty(_ args: [String], wantOutput: Bool = false) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: porttyPath)
    process.arguments = args
    let pipe = Pipe()
    // share prints a capability URL; it must never reach a log, so stdout is discarded unless an id is wanted.
    process.standardOutput = wantOutput ? pipe : FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { stop("could not run portty \(args.first ?? "")") }
    let out = wantOutput ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { stop("portty \(args.first ?? "") exited \(process.terminationStatus)") }
    return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func scutil(_ key: String) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
    process.arguments = ["--get", key]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    let text = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}

func shellHostname() -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/hostname")
    let pipe = Pipe()
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return nil }
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
}

// MARK: - Redaction

/// Names that must not reach a committed fixture. Lowercased; matching is ASCII case-insensitive.
func privateNames(fqdn: String?) -> [[UInt8]] {
    var names: [String] = [NSUserName(), ".ts.net", "/Users/"]
    names += NSFullUserName().split(separator: " ").map(String.init)
    for key in ["LocalHostName", "ComputerName"] { if let value = scutil(key) { names.append(value) } }
    if let host = shellHostname() {
        names.append(host)
        let labels = host.split(separator: ".").map(String.init)
        if labels.count > 1 {
            names.append(labels.dropFirst().joined(separator: "."))
            names += labels.dropFirst()
        }
        if let first = labels.first, first.count > 3 { names.append(first) }
    }
    if let fqdn {
        let labels = fqdn.split(separator: ".").map(String.init)
        names += labels.prefix(2)
    }
    var seen = Set<String>()
    return names.map { $0.lowercased() }
        .filter { $0.utf8.count > 2 && seen.insert($0).inserted }
        .sorted { $0.utf8.count > $1.utf8.count }
        .map { Array($0.utf8) }
}

func lowerASCII(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte }

func findAll(_ needle: [UInt8], in haystack: [UInt8]) -> [Int] {
    guard !needle.isEmpty, haystack.count >= needle.count else { return [] }
    var hits: [Int] = []
    for start in 0...(haystack.count - needle.count) {
        var match = true
        for offset in 0..<needle.count where lowerASCII(haystack[start + offset]) != needle[offset] {
            match = false
            break
        }
        if match { hits.append(start) }
    }
    return hits
}

func redact(_ bytes: [UInt8], names: [[UInt8]]) -> [UInt8] {
    var out = bytes
    for needle in names {
        for start in findAll(needle, in: out) {
            for offset in 0..<needle.count { out[start + offset] = 0x78 }
        }
    }
    return out
}

// MARK: - Recording

enum Dir: String { case server, client }

struct Rec {
    var dir: Dir
    var t: Int
    var data: Data?
    var text: String?
    var closeCode: Int?
    var closeReason: String?
}

final class Wire: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var recs: [Rec] = []
    private var lastEvent = Date()
    private var openedAt: Date?
    private var failure: String?
    private var task: URLSessionWebSocketTask!
    private var session: URLSession!

    init(url: URL, origin: String) {
        super.init()
        var request = URLRequest(url: url)
        request.setValue(origin, forHTTPHeaderField: "Origin")
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: OperationQueue())
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = 1 << 20
        task.resume()
        guard waitFor(timeout: 15, { self.isOpen || self.failureText != nil }), isOpen else {
            stop("websocket did not open: \(failureText ?? "timeout")")
        }
    }

    var isOpen: Bool { lock.withLock { openedAt != nil } }
    var failureText: String? { lock.withLock { failure } }
    var records: [Rec] { lock.withLock { recs } }

    private func append(_ dir: Dir, data: Data? = nil, text: String? = nil, code: Int? = nil, reason: String? = nil) {
        lock.withLock {
            let t = Int((Date().timeIntervalSince(openedAt ?? Date())) * 1000)
            recs.append(Rec(dir: dir, t: t, data: data, text: text, closeCode: code, closeReason: reason))
            lastEvent = Date()
        }
    }

    private func pump() {
        task.receive { [self] result in
            switch result {
            case .success(let message):
                switch message {
                case .data(let data): append(.server, data: data)
                case .string(let text): append(.server, text: text)
                @unknown default: break
                }
                pump()
            case .failure(let error):
                lock.withLock { if failure == nil { failure = "receive: \((error as? URLError)?.code.rawValue ?? 0)" } }
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        lock.withLock { openedAt = Date() }
        pump()
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        append(.server, code: closeCode.rawValue, reason: String(decoding: reason ?? Data(), as: UTF8.self))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            lock.withLock { if failure == nil { failure = "complete: \((error as? URLError)?.code.rawValue ?? 0)" } }
        }
    }

    func send(_ message: URLSessionWebSocketTask.Message) {
        switch message {
        case .data(let data): append(.client, data: data)
        case .string(let text): append(.client, text: text)
        @unknown default: break
        }
        let done = DispatchSemaphore(value: 0)
        let error = Box<Error?>(nil)
        task.send(message) { error.value = $0; done.signal() }
        done.wait()
        if let error = error.value { stop("send failed: \(error)") }
    }

    func sendFrame(_ bytes: [UInt8]) { send(.data(Data(bytes))) }

    func closeNormally() {
        task.cancel(with: .normalClosure, reason: nil)
        Thread.sleep(forTimeInterval: 0.3)
    }

    /// Polls until `condition` holds or `timeout` seconds pass.
    @discardableResult
    func waitFor(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }

    func waitQuiet(_ seconds: TimeInterval, timeout: TimeInterval = 20) {
        waitFor(timeout: timeout) { self.lock.withLock { Date().timeIntervalSince(self.lastEvent) >= seconds } }
    }

    func waitOffsetMeta(timeout: TimeInterval = 10) {
        guard waitFor(timeout: timeout, { self.offsetMeta != nil }) else { stop("no offset meta within \(timeout)s") }
    }

    func waitClose(timeout: TimeInterval) -> Rec? {
        waitFor(timeout: timeout) { self.records.contains { $0.closeCode != nil } }
        return records.first { $0.closeCode != nil }
    }

    func waitGrid(cols: Int, rows: Int, after index: Int, timeout: TimeInterval = 5) -> Bool {
        waitFor(timeout: timeout) { Wire.grids(self.records, from: index).contains { $0.0 == cols && $0.1 == rows } }
    }

    // MARK: Frame queries

    static func json(_ data: Data?, type: UInt8) -> [String: Any]? {
        guard let data, data.first == type,
            let object = try? JSONSerialization.jsonObject(with: data.dropFirst()) as? [String: Any]
        else { return nil }
        return object
    }

    static func grids(_ recs: [Rec], from index: Int) -> [(Int, Int)] {
        recs.dropFirst(index).compactMap { rec in
            guard rec.dir == .server, let d = rec.data, d.count >= 5, d[d.startIndex] == 0x02 else { return nil }
            let b = [UInt8](d)
            return (Int(b[1]) << 8 | Int(b[2]), Int(b[3]) << 8 | Int(b[4]))
        }
    }

    var offsetMeta: UInt64? {
        for rec in records where rec.dir == .server {
            if let meta = Wire.json(rec.data, type: 0x20), let n = meta["offset"] as? NSNumber { return n.uint64Value }
        }
        return nil
    }

    var replayMode: String? {
        for rec in records where rec.dir == .server {
            if let meta = Wire.json(rec.data, type: 0x20), let mode = meta["replay"] as? String { return mode }
        }
        return nil
    }

    /// The Mac's ring end as the client computes it: offset meta plus the whole length of every later output frame.
    var computedResumeOffset: UInt64 {
        var base: UInt64?
        var total: UInt64 = 0
        for rec in records where rec.dir == .server {
            if base == nil {
                if let meta = Wire.json(rec.data, type: 0x20), let n = meta["offset"] as? NSNumber { base = n.uint64Value }
            } else if let d = rec.data, d.first == 0x01 {
                total += UInt64(d.count)
            }
        }
        guard let base else { stop("no offset meta in the recording") }
        return base + total
    }

    var firstGrid: (Int, Int)? { Wire.grids(records, from: 0).first }
}

// MARK: - Mac access

struct Mac {
    let fqdn: String
    var origin: String { "https://\(fqdn):\(port)" }

    func http(_ path: String, post: Bool) -> (Int, Data) {
        var request = URLRequest(url: URL(string: "\(origin)\(path)")!)
        if post {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)
        }
        request.timeoutInterval = 15
        let session = URLSession(configuration: .ephemeral)
        let done = DispatchSemaphore(value: 0)
        let result = Box<(Int, Data)>((0, Data()))
        session.dataTask(with: request) { data, response, _ in
            result.value = ((response as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data())
            done.signal()
        }.resume()
        done.wait()
        return result.value
    }

    func mintCap(_ path: String) -> String {
        let (status, body) = http(path, post: true)
        guard status == 200, let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let cap = object["cap"] as? String, !cap.isEmpty
        else { stop("capability mint failed for \(path.hasPrefix("/api/peer/desktop") ? "desktop" : "session"): status \(status)") }
        return cap
    }

    func sessionID(named name: String) -> String {
        let (status, body) = http("/api/sessions/meta", post: false)
        guard status == 200, let items = try? JSONSerialization.jsonObject(with: body) as? [[String: Any]] else {
            stop("sessions meta failed: status \(status)")
        }
        guard let id = items.first(where: { $0["name"] as? String == name })?["id"] as? String else {
            stop("session \(name) is not shared")
        }
        return id
    }

    func wire(path: String, cap: String, resume: UInt64? = nil, client: Bool = true, clientName: String = "portty-capture") -> Wire {
        var components = URLComponents()
        components.scheme = "wss"
        components.host = fqdn
        components.port = port
        components.path = path
        var query = [URLQueryItem(name: "cap", value: cap)]
        if let resume { query.append(URLQueryItem(name: "resume", value: String(resume))) }
        if client { query.append(URLQueryItem(name: "client", value: clientName)) }
        components.queryItems = query
        return Wire(url: components.url!, origin: origin)
    }
}

// MARK: - Capture

func ensureCaptureSession() {
    let listing = runPortty(["list", "--local", "--json"], wantOutput: true)
    if let root = try? JSONSerialization.jsonObject(with: Data(listing.utf8)) as? [String: Any],
        let local = root["local"] as? [[String: Any]],
        let old = local.first(where: { $0["name"] as? String == captureSession })?["id"] as? String
    {
        runPortty(["kill", old])
    }
    let id = runPortty(["new", "/tmp"], wantOutput: true)
    guard !id.isEmpty else { stop("portty new returned no id") }
    runPortty(["rename", id, captureSession])
    runPortty(["share", captureSession])
}

typealias Scenario = (name: String, recs: [Rec])

func terminalWire(_ mac: Mac, _ id: String, resume: UInt64? = nil) -> Wire {
    mac.wire(path: "/sessions/\(id)/ws", cap: mac.mintCap("/api/peer/sessions/\(id)/cap"), resume: resume)
}

let echoInput = Data([0x10]) + Data("echo portty-fixture\r".utf8)

/// Full replay, one typed echo, then the ring end R as the client computes it.
func coldJoin(_ mac: Mac, _ id: String) -> (wire: Wire, resume: UInt64) {
    let wire = terminalWire(mac, id)
    wire.waitOffsetMeta()
    wire.waitQuiet(1)
    wire.send(.data(echoInput))
    Thread.sleep(forTimeInterval: 1)
    wire.waitQuiet(1)
    let resume = wire.computedResumeOffset
    wire.closeNormally()
    return (wire, resume)
}

func resumeDelta(_ mac: Mac, _ id: String, resume: UInt64) -> Wire {
    let wire = terminalWire(mac, id, resume: resume)
    wire.waitOffsetMeta()
    wire.send(.data(echoInput))
    Thread.sleep(forTimeInterval: 1)
    wire.closeNormally()
    return wire
}

func deltaMatches(_ wire: Wire, _ resume: UInt64) -> Bool { wire.offsetMeta == resume && wire.replayMode == "delta" }

func describe(_ wire: Wire, _ resume: UInt64) -> String {
    "R=\(resume), Mac offset meta=\(wire.offsetMeta.map(String.init) ?? "none"), replay=\(wire.replayMode ?? "none")"
}

func capture(fqdn: String) {
    let mac = Mac(fqdn: fqdn)
    ensureCaptureSession()
    Thread.sleep(forTimeInterval: 1)
    var id = mac.sessionID(named: captureSession)
    var (cold, resume) = coldJoin(mac, id)
    var delta = resumeDelta(mac, id, resume: resume)
    if !deltaMatches(delta, resume) {
        FileHandle.standardError.write(Data("resume-delta mismatch (\(describe(delta, resume))); retrying once on a fresh session\n".utf8))
        // The failed delta connect wrote into the ring, so a clean retry needs a fresh session.
        ensureCaptureSession()
        Thread.sleep(forTimeInterval: 1)
        id = mac.sessionID(named: captureSession)
        (cold, resume) = coldJoin(mac, id)
        delta = resumeDelta(mac, id, resume: resume)
        guard deltaMatches(delta, resume) else {
            stop("RULE 0: the offset model is wrong (\(describe(delta, resume))). Nothing written.")
        }
    }
    finish(mac: mac, id: id, cold: cold, delta: delta, resume: resume)
}

func finish(mac: Mac, id: String, cold: Wire, delta: Wire, resume: UInt64) {
    func terminal(resume: UInt64? = nil) -> Wire { terminalWire(mac, id, resume: resume) }

    // resume-stale: an offset past the ring end is a full replay, never an error.
    let staleResume = resume + 1_000_000
    let stale = terminal(resume: staleResume)
    stale.waitOffsetMeta()
    stale.waitQuiet(0.5)
    stale.closeNormally()
    guard stale.replayMode == "full" else { stop("resume-stale did not get replay full (\(stale.replayMode ?? "none")). Nothing written.") }

    // resize: report must not move the grid, claim must. Claim back so the session ends as it started.
    guard let original = cold.firstGrid else { stop("cold-join has no grid frame. Nothing written.") }
    guard !(original.0 == 100 && original.1 == 30) else { stop("the session already has a 100x30 grid; the claim would prove nothing. Nothing written.") }
    let resize = terminal()
    resize.waitOffsetMeta()
    resize.waitQuiet(1)
    resize.sendFrame([0x11, 0x00, 0x64, 0x00, 0x1E])
    Thread.sleep(forTimeInterval: 1)
    let claimIndex = resize.records.count
    resize.sendFrame([0x11, 0x00, 0x64, 0x00, 0x1E, 0x01])
    guard resize.waitGrid(cols: 100, rows: 30, after: claimIndex) else { stop("no 100x30 grid push after the claim. Nothing written.") }
    resize.waitQuiet(1)
    let backIndex = resize.records.count
    resize.sendFrame([0x11, UInt8(original.0 >> 8), UInt8(original.0 & 0xFF), UInt8(original.1 >> 8), UInt8(original.1 & 0xFF), 0x01])
    guard resize.waitGrid(cols: original.0, rows: original.1, after: backIndex) else { stop("the claim back to \(original.0)x\(original.1) was not acknowledged. Nothing written.") }
    resize.waitQuiet(1)
    resize.closeNormally()

    // share-stopped: unshare closes viewers with 1000 "share stopped"; share again afterwards.
    let stopped = terminal()
    stopped.waitOffsetMeta()
    stopped.waitQuiet(1)
    runPortty(["unshare", captureSession])
    let close = stopped.waitClose(timeout: 10)
    runPortty(["share", captureSession])
    guard let close, close.closeCode == 1000, close.closeReason == "share stopped" else {
        stop("share-stopped did not end with 1000 \"share stopped\" (\(close?.closeCode.map(String.init) ?? "no close"), \(close?.closeReason ?? "")). Nothing written.")
    }
    Thread.sleep(forTimeInterval: 1)

    // Desktop hello exchange; no offer is sent.
    let desktop = mac.wire(path: "/desktop/ws", cap: mac.mintCap("/api/peer/desktop/cap"), client: false)
    desktop.send(.string(#"{"type":"hello","v":1,"caps":{"video":1,"input":1}}"#))
    guard desktop.waitFor(timeout: 10, { desktop.records.contains { $0.dir == .server && $0.text != nil } }) else {
        stop("no desktop hello within 10s. Nothing written.")
    }
    desktop.waitQuiet(0.5)
    desktop.closeNormally()

    let names = privateNames(fqdn: mac.fqdn)
    let terminalScenarios: [Scenario] = [
        ("cold-join", cold.records), ("resume-delta", delta.records), ("resume-stale", stale.records),
        ("resize", resize.records), ("share-stopped", stopped.records),
    ]
    var terminalLines: [String] = []
    for (name, recs) in terminalScenarios {
        if name == "resume-delta" { terminalLines.append(#"{"scenario":"resume-delta","dir":"client","t":0,"resume":\#(resume)}"#) }
        if name == "resume-stale" { terminalLines.append(#"{"scenario":"resume-stale","dir":"client","t":0,"resume":\#(staleResume)}"#) }
        terminalLines += lines(scenario: name, recs: redactedRecords(recs, names: names))
    }
    let desktopLines = lines(scenario: "desktop-hello", recs: redactedRecords(desktop.records, names: names))

    let root = FileManager.default.currentDirectoryPath + "/PorttyKit/Tests/PorttyKitTests/Fixtures/mac-v2.0.1"
    try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    do {
        try (terminalLines.joined(separator: "\n") + "\n").write(toFile: root + "/live-terminal.jsonl", atomically: true, encoding: .utf8)
        try (desktopLines.joined(separator: "\n") + "\n").write(toFile: root + "/live-desktop.jsonl", atomically: true, encoding: .utf8)
    } catch { stop("could not write the fixtures: \(error)") }
    print("CAPTURE OK R=\(resume) stale=\(staleResume) grid=\(original.0)x\(original.1)")
}

/// Output (0x01) and title (0x03) payloads are redacted over their concatenation and split back at the original
/// boundaries; server texts are redacted individually. Meta frames are never touched, so their JSON stays valid.
func redactedRecords(_ recs: [Rec], names: [[UInt8]]) -> [Rec] {
    var out = recs
    let indices = out.indices.filter { out[$0].dir == .server && (out[$0].data?.first == 0x01 || out[$0].data?.first == 0x03) }
    let joined = indices.flatMap { [UInt8](out[$0].data!.dropFirst()) }
    let clean = redact(joined, names: names)
    var cursor = 0
    for index in indices {
        let type = out[index].data!.first!
        let length = out[index].data!.count - 1
        out[index].data = Data([type]) + Data(clean[cursor..<(cursor + length)])
        cursor += length
    }
    for index in out.indices where out[index].dir == .server {
        if let text = out[index].text { out[index].text = String(decoding: redact(Array(text.utf8), names: names), as: UTF8.self) }
    }
    return out
}

func lines(scenario: String, recs: [Rec]) -> [String] {
    recs.map { rec in
        let head = #"{"scenario":"\#(scenario)","dir":"\#(rec.dir.rawValue)","t":\#(rec.t)"#
        if let code = rec.closeCode { return head + #","close":\#(code),"reason":\#(jsonString(rec.closeReason ?? ""))}"# }
        if let data = rec.data { return head + #","hex":"\#(hexString(data))"}"# }
        return head + #","text":\#(jsonString(rec.text ?? ""))}"#
    }
}

// MARK: - Grid helpers (plan 02-06 device spike)

/// The only session these modes may touch. The user's own sessions are never joined, let alone claimed.
let spikeSession = "portty-mobile-spike"

func spikeWire(_ mac: Mac, session: String) -> Wire {
    guard session == spikeSession else { stop("refusing session \"\(session)\": only \(spikeSession) may be used") }
    let id = mac.sessionID(named: session)
    let cap = mac.mintCap("/api/peer/sessions/\(id)/cap")
    return mac.wire(path: "/sessions/\(id)/ws", cap: cap, clientName: "portty-grid")
}

/// Joins the spike session and prints the grid the Mac announces first (a pure viewer: no resize, no claim).
func printGrid(fqdn: String, session: String) {
    let wire = spikeWire(Mac(fqdn: fqdn), session: session)
    guard wire.waitFor(timeout: 10, { wire.firstGrid != nil }), let grid = wire.firstGrid else {
        stop("no grid frame within 10s")
    }
    wire.closeNormally()
    print("GRID \(grid.0)x\(grid.1)")
}

/// Claims the grid (flag 0x01) on the spike session and prints the grid the Mac echoes back.
func claimGrid(fqdn: String, session: String, cols: Int, rows: Int) {
    guard (1...0xFFFF).contains(cols), (1...0xFFFF).contains(rows) else { stop("cols and rows must be 1...65535") }
    let wire = spikeWire(Mac(fqdn: fqdn), session: session)
    wire.waitOffsetMeta()
    let index = wire.records.count
    wire.sendFrame([0x11, UInt8(cols >> 8), UInt8(cols & 0xFF), UInt8(rows >> 8), UInt8(rows & 0xFF), 0x01])
    // A claim of the grid the session already has may not be echoed; the announced grid then already matches.
    guard wire.waitGrid(cols: cols, rows: rows, after: index) || Wire.grids(wire.records, from: 0).last.map({ $0 == (cols, rows) }) == true else {
        stop("the Mac did not confirm \(cols)x\(rows) (last grid \(Wire.grids(wire.records, from: 0).last.map { "\($0.0)x\($0.1)" } ?? "none"))")
    }
    wire.closeNormally()
    print("GRID \(cols)x\(rows)")
}

// MARK: - Verify

func verifyRedaction(files: [String]) {
    let names = privateNames(fqdn: ProcessInfo.processInfo.environment["PORTTY_FIXTURE_HOST"])
    var problems: [String] = []

    func scan(_ bytes: [UInt8], label: String) {
        for needle in names where !findAll(needle, in: bytes).isEmpty {
            problems.append("\(label): contains a private name (\(needle.count) characters)")
        }
        if !findAll(Array("cap=".utf8), in: bytes).isEmpty { problems.append("\(label): contains a capability query") }
        let tail = Array("tail".utf8)
        for start in findAll(tail, in: bytes) {
            let rest = bytes.dropFirst(start + 4).prefix(6).map(lowerASCII)
            if rest.count == 6 && rest.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }) {
                problems.append("\(label): looks like a tailnet label")
            }
        }
    }

    for file in files {
        guard let content = try? String(contentsOfFile: file, encoding: .utf8) else { stop("cannot read \(file)") }
        var payloads: [String: [UInt8]] = [:]
        var firstLine: [String: Int] = [:]
        for (index, line) in content.split(separator: "\n", omittingEmptySubsequences: true).enumerated() {
            let lineNo = index + 1
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let scenario = object["scenario"] as? String
            else { stop("\(file):\(lineNo): not a capture line") }
            firstLine[scenario] = firstLine[scenario] ?? lineNo
            if let hex = object["hex"] as? String {
                guard let data = hexData(hex) else { stop("\(file):\(lineNo): bad hex") }
                if object["dir"] as? String == "server" { payloads[scenario, default: []] += [UInt8](data.dropFirst()) }
            }
            if let text = object["text"] as? String { scan(Array(text.utf8), label: "\(file):\(lineNo) (\(scenario)) text") }
            if let reason = object["reason"] as? String { scan(Array(reason.utf8), label: "\(file):\(lineNo) (\(scenario)) close reason") }
        }
        for (scenario, bytes) in payloads {
            scan(bytes, label: "\(file):\(firstLine[scenario] ?? 0) (\(scenario)) payloads")
        }
    }
    if problems.isEmpty {
        print("REDACTION OK: no user name, host name, tailnet label, .ts.net name, /Users/ path or capability query in any decoded payload")
    } else {
        for problem in problems { FileHandle.standardError.write(Data((problem + "\n").utf8)) }
        exit(1)
    }
}

// MARK: - Entry

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "capture" where arguments.count == 2:
    capture(fqdn: arguments[1])
case "verify-redaction" where arguments.count >= 2:
    verifyRedaction(files: Array(arguments.dropFirst()))
case "grid" where arguments.count == 3:
    printGrid(fqdn: arguments[1], session: arguments[2])
case "claim" where arguments.count == 5:
    guard let cols = Int(arguments[3]), let rows = Int(arguments[4]) else { stop("COLS and ROWS must be numbers") }
    claimGrid(fqdn: arguments[1], session: arguments[2], cols: cols, rows: rows)
default:
    stop("usage: capture-fixtures.swift capture FQDN | verify-redaction FILE... | grid FQDN SESSION | claim FQDN SESSION COLS ROWS")
}
