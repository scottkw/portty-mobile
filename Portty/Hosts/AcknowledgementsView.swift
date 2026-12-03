import SwiftUI

/// Licences for everything bundled in the app (TERM-10, UI-SPEC Registry Safety).
struct AcknowledgementsView: View {
    struct Entry: Hashable {
        let name: String
        let subtitle: String
        /// `.txt` files in the app bundle, shown in this order.
        let resources: [String]
    }

    static let entries = [
        Entry(name: "SwiftTerm", subtitle: "MIT License", resources: ["SwiftTerm-LICENSE"]),
        Entry(name: "Symbols Nerd Font Mono", subtitle: "MIT, SIL OFL 1.1, Apache 2.0 and CC BY 4.0 glyph sets",
              resources: ["SymbolsNerdFontMono-LICENSE", "NerdFonts-GlyphSets"]),
        // The bundled viewer forks the Mac's desktop client (DesktopViewer/src/upstream).
        Entry(name: "Portty desktop viewer", subtitle: "MIT License", resources: ["PorttyViewer-LICENSE"]),
    ]

    /// nil when any of the entry's files is missing or unreadable; the test catches that before release.
    static func text(for entry: Entry) -> String? {
        var parts: [String] = []
        for name in entry.resources {
            guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { return nil }
            parts.append(text)
        }
        return parts.joined(separator: "\n\n")
    }

    var body: some View {
        List(Self.entries, id: \.self) { entry in
            NavigationLink {
                ScrollView {
                    Text(Self.text(for: entry) ?? "This licence text is missing from the app.")
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle(entry.name)
                .navigationBarTitleDisplayMode(.inline)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name)
                    Text(entry.subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}
