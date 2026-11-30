import Foundation
import Testing

/// Loads files vendored from the Mac repo under Fixtures/mac-<tag>/ (provenance in Fixtures/README.md).
enum Fixtures {
    /// Both tag directories; every tag-artifact test runs against each.
    static let tags = ["mac-v2.0.0", "mac-v2.0.1"]

    /// The ten files vendored per tag. FixtureParityTests names them explicitly so files added to one
    /// tag directory later (handwritten signalling lines, live captures) do not break the parity check.
    static let vendoredFiles = [
        "signal-v1.jsonl", "signal-guest-v1.jsonl", "input-v1.jsonl",
        "ris-replay.json", "wrapped-replay.json", "softwrap-replay.json", "charset-link-replay.json",
        "preview-frames.json", "path-click.json", "close_reasons.go.txt",
    ]

    struct Missing: Error { let path: String }
    struct BadHex: Error { let text: String }
    struct BadBase64: Error { let text: String }

    static func data(_ tag: String, _ file: String) throws -> Data {
        guard let root = Bundle.module.url(forResource: "Fixtures", withExtension: nil) else {
            throw Missing(path: "Fixtures")
        }
        return try Data(contentsOf: root.appendingPathComponent(tag).appendingPathComponent(file))
    }

    static func decode<T: Decodable>(_ type: T.Type, _ tag: String, _ file: String) throws -> T {
        try JSONDecoder().decode(type, from: data(tag, file))
    }

    static func hex(_ text: String) throws -> Data {
        // UInt8(_:radix:) also accepts a leading "+" or "-", so check for ASCII hex digits first (WR-08).
        guard text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46) }), text.count.isMultiple(of: 2)
        else { throw BadHex(text: text) }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { throw BadHex(text: text) }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    static func base64(_ text: String) throws -> Data {
        guard let bytes = Data(base64Encoded: text) else { throw BadBase64(text: text) }
        return bytes
    }
}
