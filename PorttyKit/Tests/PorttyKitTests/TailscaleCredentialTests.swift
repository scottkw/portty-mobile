import Foundation
import Testing
@testable import PorttyKit

@Suite("TailscaleCredentialTests")
struct TailscaleCredentialTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 2026-12-01 10:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_119_200)

    private func at(days: Int, hours: Int = 0) -> Date {
        Self.utc.date(byAdding: .hour, value: days * 24 + hours, to: now)!
    }

    // MARK: Redaction

    private func eightCharWindows(_ secret: String) -> [String] {
        let chars = Array(secret)
        return (0...(chars.count - 8)).map { String(chars[$0..<($0 + 8)]) }
    }

    @Test func apiKeyPrintsOnlyKindAndLength() {
        let key = "tskey-api-kAbC123CNTRL-secretpart0123456789abcdef"
        let credential = TailscaleCredential.apiKey(key)
        for text in [String(describing: credential), credential.debugDescription, "\(credential)"] {
            #expect(text.contains("apiKey"))
            #expect(text.contains("\(key.count)"))
            #expect(!text.contains(key))
            for window in eightCharWindows(key) { #expect(!text.contains(window)) }
        }
    }

    @Test func oauthClientPrintsNeitherSecretNorId() {
        let secret = "tskey-client-kXyZ987CNTRL-zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"
        let id = "kXyZ987CNTRL"
        let credential = TailscaleCredential.oauthClient(id: id, secret: secret)
        for text in [String(describing: credential), credential.debugDescription] {
            #expect(text.contains("oauthClient"))
            #expect(!text.contains(id))
            for window in eightCharWindows(secret) { #expect(!text.contains(window)) }
        }
        #expect(credential.clientIDSuffix == "NTRL")
        #expect(TailscaleCredential.apiKey("tskey-api-a-b").clientIDSuffix == nil)
        #expect(credential.kind == .oauthClient)
    }

    // MARK: Expiry

    @Test func laterTodayIsZeroDaysAndExpiringSoon() {
        let expires = at(days: 0, hours: 5)
        #expect(KeyExpiry.daysLeft(expiresAt: expires, now: now, calendar: Self.utc) == 0)
        #expect(KeyExpiry.status(expiresAt: expires, now: now, calendar: Self.utc) == .expiringSoon(0))
    }

    @Test(arguments: [(1, 1), (7, 7)])
    func upToSevenDaysIsExpiringSoon(days: Int, expected: Int) {
        let status = KeyExpiry.status(expiresAt: at(days: days), now: now, calendar: Self.utc)
        #expect(status == .expiringSoon(expected))
    }

    @Test func eightDaysIsOk() {
        #expect(KeyExpiry.status(expiresAt: at(days: 8), now: now, calendar: Self.utc) == .ok(8))
    }

    @Test func tomorrowEarlyMorningIsOneCalendarDay() {
        // 11 hours from now crosses midnight: calendar days, not 24-hour blocks.
        #expect(KeyExpiry.daysLeft(expiresAt: at(days: 0, hours: 15), now: now, calendar: Self.utc) == 1)
    }

    @Test func expiredAtOrAfterTheInstant() {
        #expect(KeyExpiry.status(expiresAt: now, now: now, calendar: Self.utc) == .expired)
        #expect(KeyExpiry.status(expiresAt: at(days: -3), now: now, calendar: Self.utc) == .expired)
        #expect(KeyExpiry.daysLeft(expiresAt: at(days: -3), now: now, calendar: Self.utc) == 0)
    }

    // MARK: Key id (A1)

    @Test func apiKeyIDParsesPerA1() {
        #expect(KeyExpiry.apiKeyID("tskey-api-kAbC123CNTRL-secretpart") == "kAbC123CNTRL")
        #expect(KeyExpiry.apiKeyID("garbage") == nil)
        #expect(KeyExpiry.apiKeyID("tskey-auth-x-y") == nil)
        #expect(KeyExpiry.apiKeyID("tskey-api--y") == nil)
    }

    // MARK: Store

    @Test func storeKeepsOneCredentialAtATime() throws {
        let store = InMemoryCredentialStore()
        #expect(try store.load() == nil)
        try store.save(StoredCredential(credential: .apiKey("tskey-api-a-b"), expiresAt: at(days: 3), expirySource: .lookup))
        try store.save(StoredCredential(credential: .oauthClient(id: "id1234", secret: "s"), expiresAt: nil, expirySource: nil))
        let loaded = try #require(try store.load())
        #expect(loaded.credential == .oauthClient(id: "id1234", secret: "s"))
        #expect(loaded.expiresAt == nil)
        try store.delete()
        #expect(try store.load() == nil)
    }

    @Test func storedCredentialKeepsManualExpiry() throws {
        let store = InMemoryCredentialStore()
        let expires = at(days: 30)
        try store.save(StoredCredential(credential: .apiKey("tskey-api-a-b"), expiresAt: expires, expirySource: .manual))
        let loaded = try #require(try store.load())
        #expect(loaded.expiresAt == expires)
        #expect(loaded.expirySource == .manual)
    }

    @Test func lockedIsNotAnExpiredKey() {
        #expect(CredentialStoreError.locked != CredentialStoreError.failure(-25308))
    }
}
