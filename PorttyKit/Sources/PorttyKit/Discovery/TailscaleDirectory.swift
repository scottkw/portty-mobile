import Foundation

/// Lists the tailnet's devices and, for an API key, its expiry. The live conformer is plan 02-08; this scripted
/// one is the second conformer (tests and Demo Mode), mirroring the locked MacBackend seam exception to the
/// three-examples rule.
public protocol TailscaleDirectory: Sendable {
    func devices() async throws -> [TailscaleDevice]
    /// nil for an OAuth client (no expiry to look up).
    func keyExpiry() async throws -> Date?
}

public enum TailscaleDirectoryError: Error, Equatable, Sendable {
    /// Only a rejected credential can lead to "key expired" (DISC-08).
    case credentialRejected
    /// A network failure: never a reason to call the key expired.
    case transient(String)
    case malformed(String)
}

public struct ScriptedTailscaleDirectory: TailscaleDirectory {
    public var devicesResult: Result<[TailscaleDevice], TailscaleDirectoryError>
    public var expiry: Date?

    public init(devicesResult: Result<[TailscaleDevice], TailscaleDirectoryError>, expiry: Date?) {
        self.devicesResult = devicesResult
        self.expiry = expiry
    }

    public func devices() async throws -> [TailscaleDevice] { try devicesResult.get() }

    public func keyExpiry() async throws -> Date? { expiry }

    /// Two Macs and a phone under the reserved .invalid domain.
    public static let demo = ScriptedTailscaleDirectory(
        devicesResult: .success([
            TailscaleDevice(name: "studio.demo.invalid", os: "macOS", tags: [], isExternal: false, connectedToControl: true),
            TailscaleDevice(name: "laptop.demo.invalid", os: "macOS", tags: [], isExternal: false, connectedToControl: true),
            TailscaleDevice(name: "phone.demo.invalid", os: "iOS", tags: [], isExternal: false, connectedToControl: true),
        ]),
        expiry: nil
    )
}
