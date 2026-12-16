import SwiftUI

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var exportURL: URL?

    var body: some View {
        List {
            if model.runHistory.isEmpty {
                Section {
                    Text("Noch keine Einträge.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(model.runHistory) { entry in
                    Section {
                        ForEach(Array(entry.lines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundStyle(color(for: line))
                        }
                    } header: {
                        Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Verlauf")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let exportURL {
                    ShareLink(item: exportURL) {
                        Label("Verlauf exportieren", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .onAppear {
            model.runHistory = RunLogStore.load()
            writeExport()
        }
        .onChange(of: model.runHistory) { _, _ in
            writeExport()
        }
    }

    private func writeExport() {
        guard !model.runHistory.isEmpty else {
            exportURL = nil
            return
        }
        let document = RunLogStore.document(model.runHistory)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("run-log.txt")
        do {
            try Data(document.utf8).write(to: url, options: .atomic)
            exportURL = url
        } catch {
            exportURL = nil
        }
    }

    private func color(for line: String) -> Color {
        if line.hasPrefix("OK") || line.hasPrefix("Probelauf") { return .secondary }
        if line.hasPrefix(String(localized: "Abgelehnt"))
            || line.hasPrefix(String(localized: "Unbestätigt"))
            || line.hasPrefix(String(localized: "Vorprüfung gestoppt")) {
            return .red
        }
        if line.hasPrefix(String(localized: "Abgebrochen")) { return .orange }
        return .primary
    }
}

#Preview {
    NavigationStack {
        HistoryView()
    }
    .environment(AppModel())
}
