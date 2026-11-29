#if DIAGNOSTICS
import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @State private var model = DiagnosticsModel()

    var body: some View {
        NavigationStack {
            List {
                Section("Mac") {
                    TextField("MagicDNS name of your Mac", text: $model.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onSubmit { model.saveHost() }
                }
                Section {
                    Button("Run all") { Task { await model.runAll() } }
                        .disabled(model.isRunning)
                    Button("Copy results (JSON)") { UIPasteboard.general.string = model.resultsJSON() }
                }
                Section("Checks") {
                    ForEach(model.rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(row.id.rawValue) \(row.title)")
                                Spacer()
                                Button("Run") { Task { await model.run(row.id) } }
                                    .buttonStyle(.borderless)
                                    .disabled(model.isRunning)
                            }
                            Text(summary(row)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Diagnostics")
        }
    }

    private func summary(_ row: DiagnosticsRow) -> String {
        let time = row.ms.map { " \($0) ms" } ?? ""
        return "\(row.status.rawValue)\(time) \(row.detail)"
    }
}
#endif
