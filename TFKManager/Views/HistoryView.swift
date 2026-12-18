import SwiftUI
import TFKManagerCore

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var exportURL: URL?

    private var isRemote: Bool { model.isRemoteMode }

    var body: some View {
        List {
            if isRemote {
                remoteContent
            } else {
                directContent
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Verlauf")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isRemote, let exportURL {
                    ShareLink(item: exportURL) {
                        Label("Durchlauf-Log exportieren…", systemImage: "square.and.arrow.up")
                    }
                }
                Button {
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isRemote ? model.remoteIsLoadingHistory : false)
                .accessibilityLabel("Verlauf neu laden")
            }
        }
        .onAppear {
            if !isRemote {
                model.runHistory = RunLogStore.load()
                writeExport()
            }
        }
        .onChange(of: model.runHistory) { _, _ in
            if !isRemote { writeExport() }
        }
        .task {
            if isRemote {
                await model.loadRemoteHistory()
            }
        }
    }

    private func reload() {
        if isRemote {
            Task { await model.loadRemoteHistory() }
        } else {
            model.runHistory = RunLogStore.load()
            writeExport()
        }
    }

    // MARK: - Remote server history

    @ViewBuilder
    private var remoteContent: some View {
        if model.remoteIsLoadingHistory && model.remoteHistory.isEmpty {
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Wird geladen…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        if let error = model.remoteHistoryError, !error.isEmpty {
            Section {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        if model.remoteHistory.isEmpty {
            if !model.remoteIsLoadingHistory {
                Section {
                    Text("Keine aufgezeichneten Durchläufe.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            ForEach(model.remoteHistory) { entry in
                Section {
                    ForEach(Array(entry.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption.monospaced())
                            .foregroundStyle(color(for: line))
                            .textSelection(.enabled)
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                        Spacer(minLength: 4)
                        if !entry.user.isEmpty {
                            Text(entry.user)
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    RemoteHistoryExportLink(entry: entry)
                }
            }
        }
    }

    // MARK: - Local direct history

    @ViewBuilder
    private var directContent: some View {
        if model.runHistory.isEmpty {
            Section {
                Text("Keine aufgezeichneten Durchläufe.")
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
        if line.hasPrefix("Abgelehnt") || line.hasPrefix("Unbestätigt")
            || line.hasPrefix("Vorprüfung") || line.hasPrefix(L10n.s("Abgelehnt"))
            || line.hasPrefix(L10n.s("Unbestätigt")) {
            return .red
        }
        if line.hasPrefix("Abgebrochen") || line.hasPrefix(L10n.s("Abgebrochen")) { return .orange }
        return .primary
    }
}

private struct RemoteHistoryExportLink: View {
    let entry: RemoteHistoryEntry
    @State private var url: URL?

    var body: some View {
        Group {
            if let url {
                ShareLink(item: url) {
                    Label("Durchlauf-Log exportieren…", systemImage: "square.and.arrow.up")
                        .font(.footnote)
                }
            }
        }
        .task(id: entry.id) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("tfk-history-\(abs(entry.id.hashValue))", isDirectory: true)
            let file = directory.appendingPathComponent("run-log.txt")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let text = entry.text.hasSuffix("\n") ? entry.text : entry.text + "\n"
                try Data(text.utf8).write(to: file, options: .atomic)
                url = file
            } catch {
                url = nil
            }
        }
    }
}

#Preview {
    NavigationStack {
        HistoryView()
    }
    .environment(AppModel())
}
