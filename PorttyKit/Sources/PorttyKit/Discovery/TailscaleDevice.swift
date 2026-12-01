import Foundation

/// One entry of `GET /api/v2/tailnet/-/devices`. Only the fields the app uses are decoded; unknown keys are ignored.
public struct TailscaleDevice: Sendable, Equatable, Decodable {
    public let name: String
    public let os: String
    public let tags: [String]
    public let isExternal: Bool
    /// nil when the API omits it (online state unknown): the Mac is probed anyway.
    public let connectedToControl: Bool?

    public init(name: String, os: String, tags: [String], isExternal: Bool, connectedToControl: Bool?) {
        self.name = name
        self.os = os
        self.tags = tags
        self.isExternal = isExternal
        self.connectedToControl = connectedToControl
    }

    private enum CodingKeys: String, CodingKey {
        case name, os, tags, isExternal, connectedToControl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        os = try c.decode(String.self, forKey: .os)
        // Wire format, not a fallback: the API omits `tags` and `isExternal` when empty / false (02-SPIKE-RESULTS).
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        isExternal = try c.decodeIfPresent(Bool.self, forKey: .isExternal) ?? false
        connectedToControl = try c.decodeIfPresent(Bool.self, forKey: .connectedToControl)
    }
}

/// The Macs worth probing, and how many device names were unusable as a MagicDNS name.
public struct MacCandidates: Sendable, Equatable {
    public let hosts: [MacHost]
    public let skippedCount: Int
}

public struct TailscaleDeviceList: Decodable {
    public let devices: [TailscaleDevice]

    /// Any decoding failure becomes one fixed message; body bytes are never echoed.
    public static func decode(_ data: Data) throws -> [TailscaleDevice] {
        do {
            return try JSONDecoder().decode(TailscaleDeviceList.self, from: data).devices
        } catch {
            throw TailscaleDirectoryError.malformed("devices response is not a device list")
        }
    }

    /// Untagged, non-shared-in, macOS (any casing, 02-SPIKE-RESULTS A3), not known to be disconnected (A5: the
    /// online field is `connectedToControl`; `lastSeen` is set even for connected devices). Deliberately no
    /// filter by user: another account's Mac must still be probed so it can show Other account.
    public static func macCandidates(_ devices: [TailscaleDevice]) -> MacCandidates {
        var hosts: [MacHost] = []
        var skipped = 0
        for device in devices
        where device.os.caseInsensitiveCompare("macOS") == .orderedSame
            && device.tags.isEmpty
            && !device.isExternal
            && device.connectedToControl != false {
            if let host = try? MacHost(device.name) {
                hosts.append(host)
            } else {
                skipped += 1
            }
        }
        return MacCandidates(hosts: hosts, skippedCount: skipped)
    }
}
