#if DIAGNOSTICS
import SwiftUI
import UIKit

private enum DiagnosticsSheet: String, Identifiable {
    case terminal
    #if DEBUG
    case desktop, webTerminal
    #endif
    var id: String { rawValue }
}

/// Pitfall 6: only a fresh install shows the Local Network prompt, so the answer says where it appeared.
private let localNetworkAnswers = [
    "No prompt", "Prompt at launch", "Prompt at S1", "Prompt at S3", "Prompt at S6", "Already decided earlier",
]

struct DiagnosticsView: View {
    @State private var model = DiagnosticsModel()
    @State private var sheet: DiagnosticsSheet?

    private var hostIsEmpty: Bool { model.host.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            List {
                Section("Mac") {
                    TextField("MagicDNS name of your Mac", text: $model.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onSubmit { model.saveHost() }
                    TextField("Throwaway session name", text: $model.sessionName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { model.saveSession() }
                }
                Section {
                    Button("Run all") { Task { await model.runAll() } }
                        .disabled(model.isRunning || hostIsEmpty)
                    Button("Copy results (JSON)") { UIPasteboard.general.string = model.resultsJSON() }
                } footer: {
                    // Fresh-install finding 7: with no name every row fails, so say so instead.
                    if hostIsEmpty { Text("Enter your Mac's MagicDNS name above to run the checks.") }
                }
                Section("Layout") {
                    NavigationLink("iPhone Duo Probe") { DuoProbeView() }
                }
                Section("Probe error shape (row E)") {
                    ErrorShapeSection(model: model)
                }
                Section("Checks") {
                    ForEach(model.rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(row.id.rawValue) \(row.title)")
                                Spacer()
                                controls(for: row.id)
                            }
                            Text(summary(row)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Diagnostics")
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .terminal:
                TerminalSpikeView(model: model)
            #if DEBUG
            case .desktop:
                PageSheet(
                    model: model, title: "Desktop page", load: { try await model.desktopPageURL() },
                    questions: [("Video plays", .S6), ("Touch input works (pointer moves, tap clicks)", .S7)])
            case .webTerminal:
                PageSheet(
                    model: model, title: "Mac web terminal", load: { try await model.webTerminalURL() },
                    questions: [("Mac web terminal works", .S3d)])
            #endif
            }
        }
    }

    @ViewBuilder
    private func controls(for id: RowID) -> some View {
        HStack(spacing: 12) {
            switch id {
            case .S4:
                Button("Open") { sheet = .terminal }
            #if DEBUG
            case .S3d:
                Button("Open") { sheet = .webTerminal }
            case .S7:
                Button("Open") { sheet = .desktop }
            #endif
            case .S5:
                Menu("Answer") {
                    ForEach(localNetworkAnswers, id: \.self) { answer in
                        Button(answer) { model.setHuman(.S5, answer) }
                    }
                }
            case .E:
                EmptyView()
            #if DEBUG
            case .S6:
                Button("Viewer") { sheet = .desktop }
                Button("Run") { Task { await model.run(id) } }.disabled(model.isRunning)
            #endif
            default:
                Button("Run") { Task { await model.run(id) } }.disabled(model.isRunning)
            }
        }
        .buttonStyle(.borderless)
    }

    private func summary(_ row: DiagnosticsRow) -> String {
        let time = row.ms.map { " \($0) ms" } ?? ""
        let human = row.human.map { " [\($0)]" } ?? ""
        return "\(row.status.rawValue)\(time) \(row.detail)\(human)"
    }
}

/// Row E: pick a scenario, point at a target and record what a probe returns. Records stay on screen so a
/// tap that did nothing is visible, and they feed the results JSON.
private struct ErrorShapeSection: View {
    let model: DiagnosticsModel
    @State private var recording = false

    var body: some View {
        @Bindable var model = model
        TextField("Target (empty = the Mac above)", text: $model.errorTarget)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
        Picker("Scenario", selection: $model.errorScenario) {
            ForEach(ErrorScenario.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Button {
            recording = true
            Task {
                await model.recordErrorShape()
                recording = false
            }
        } label: {
            Text(recording ? "Recording..." : "Record")
        }
        .buttonStyle(.borderedProminent)
        .disabled(recording)
        Text("Recorded: \(model.errorShapes.count)").font(.headline)
        ForEach(Array(model.errorShapes.enumerated()), id: \.offset) { index, record in
            Text("\(index + 1). \(record.scenario.rawValue): \(record.kind) tailscaleUp=\(record.tailscaleInterfaceUp ? "yes" : "no") \(record.ms) ms")
                .font(.footnote)
        }
    }
}

#if DEBUG
/// A sheet that mints a fresh capability, loads the Mac's page in a web view and asks the human what they saw.
/// The URL lives only in this view's state: dismissing the sheet drops the web view and the capability with it.
private struct PageSheet: View {
    let model: DiagnosticsModel
    let title: String
    let load: () async throws -> URL
    let questions: [(label: String, row: RowID)]
    @State private var url: URL?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                if let url {
                    DesktopWebView(url: url)
                } else if let failure {
                    Text(failure).padding()
                    Spacer()
                } else {
                    ProgressView().padding()
                    Spacer()
                }
                ForEach(questions, id: \.row) { question in
                    HStack {
                        Text(question.label)
                        Spacer()
                        Text(model.rows.first { $0.id == question.row }?.human ?? "").foregroundStyle(.secondary)
                        Button("Yes") { model.setHuman(question.row, "Yes") }
                        Button("No") { model.setHuman(question.row, "No") }
                    }
                    .padding(.horizontal)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
            .task {
                do {
                    url = try await load()
                } catch let error as RowFailure {
                    failure = error.detail
                } catch {
                    failure = "failed: \(error)"
                }
            }
        }
    }
}
#endif
#endif
