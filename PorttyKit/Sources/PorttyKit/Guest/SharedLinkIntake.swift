import Foundation

public enum SharedLinkIntakeError: Error, Equatable, Sendable {
    /// The shared text holds no URL at all.
    case noLink
    /// The first URL is not a Share Desktop link.
    case notGuestLink
}

/// The guest link in what another app shared to the Portty Share Extension. The first URL in the item decides
/// (UI-SPEC), and it must pass the same GuestLink.parse the app uses (threat T-05-44).
public enum SharedLinkIntake {
    public static func from(url: URL) -> Result<GuestLink, SharedLinkIntakeError> {
        GuestLink.parse(url.absoluteString).mapError { _ in .notGuestLink }
    }

    /// Line breaks go first, as in the app's paste sheet: Notes and Mail share wrapped links.
    public static func from(text shared: String) -> Result<GuestLink, SharedLinkIntakeError> {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            preconditionFailure("NSDataDetector refused the .link type")
        }
        let text = shared.filter { !$0.isNewline }
        guard let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text)
        else { return .failure(.noLink) }
        // The matched characters, not match.url: the detector rewrites some URLs (adds a scheme), and parse must see the raw link.
        return GuestLink.parse(String(text[range])).mapError { _ in .notGuestLink }
    }
}
