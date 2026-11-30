import Foundation

// Turns the capture files written by scripts/capture-fixtures.swift into ScriptSteps for ScriptedMacBackend.
// Line formats (hex is the whole frame, type byte included):
//   {"scenario":S,"dir":"server"|"client","t":MS,"hex":HEX}      binary frame
//   {"scenario":S,"dir":"server"|"client","t":MS,"text":TEXT}    text message
//   {"scenario":S,"dir":"server","t":MS,"close":CODE,"reason":R} close
//   {"scenario":S,"dir":"client","t":0,"resume":N}               resume marker, not a wire message
// Every line is validated, including lines of other scenarios: a bad line throws, nothing is skipped.

extension MacScript {
    public enum JSONLError: Error, Equatable {
        case malformedLine(line: Int)
        case unknownScenario(String)
    }

    public static func terminalSteps(jsonl: String, scenario: String) throws -> [ScriptStep] {
        try steps(jsonl: jsonl, scenario: scenario)
    }

    public static func desktopSteps(jsonl: String, scenario: String) throws -> [ScriptStep] {
        try steps(jsonl: jsonl, scenario: scenario)
    }

    private struct Line: Decodable {
        enum Dir: String, Decodable { case server, client }
        let scenario: String
        let dir: Dir
        let hex: String?
        let text: String?
        let resume: UInt64?
        let close: Int?
        let reason: String?
    }

    private static func steps(jsonl: String, scenario: String) throws -> [ScriptStep] {
        var steps: [ScriptStep] = []
        for (index, raw) in jsonl.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard !raw.isEmpty else { continue }
            let number = index + 1
            let line: Line
            do { line = try JSONDecoder().decode(Line.self, from: Data(raw.utf8)) } catch { throw JSONLError.malformedLine(line: number) }

            let message: WireMessage?
            switch (line.hex, line.text) {
            case (let hex?, nil): message = .binary(try bytes(hex, line: number))
            case (nil, let text?): message = .text(text)
            case (nil, nil): message = nil
            case (.some, .some): throw JSONLError.malformedLine(line: number)
            }
            // A line carries exactly one of: message, close, resume marker.
            let kinds = [message != nil, line.close != nil, line.resume != nil].filter { $0 }.count
            guard kinds == 1 else { throw JSONLError.malformedLine(line: number) }
            guard line.scenario == scenario else { continue }

            if let message {
                switch line.dir {
                case .server: steps.append(.server(message))
                case .client: steps.append(.expectClient("\(scenario) line \(number)", { $0 == message }))
                }
            } else if let code = line.close {
                guard line.dir == .server, let reason = line.reason else { throw JSONLError.malformedLine(line: number) }
                steps.append(.close(code: code, reason: reason))
            }
        }
        // A mistyped scenario would otherwise script a connection that never emits or closes.
        guard !steps.isEmpty else { throw JSONLError.unknownScenario(scenario) }
        return steps
    }

    private static func bytes(_ hex: String, line: Int) throws -> Data {
        // UInt8(_:radix:) also accepts a leading "+" or "-", so check for ASCII hex digits first (WR-08).
        guard hex.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46) }), hex.count.isMultiple(of: 2)
        else { throw JSONLError.malformedLine(line: line) }
        var out = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { throw JSONLError.malformedLine(line: line) }
            out.append(byte)
            index = next
        }
        return out
    }
}
