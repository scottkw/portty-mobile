/// Title and subtitle for a surface's navigation bar (UI-SPEC U-08). Arranges strings from the existing sources (the
/// route, the Mac's display name, the presentation's status word, DesktopScreen's status line) and adds no copy.
enum SurfaceTitle {
    static func terminal(session: String, mac: String, status: String) -> (title: String, subtitle: String) {
        (session, "\(mac) · \(status)")
    }

    static func desktop(mac: String, statusLine: String) -> (title: String, subtitle: String) {
        (mac, statusLine)
    }

    /// Vertical bars (Duo outer display, inner landscape) drop custom principal views and draw the title instead.
    static func usesPrincipal(verticalBars: Bool) -> Bool { !verticalBars }
}
