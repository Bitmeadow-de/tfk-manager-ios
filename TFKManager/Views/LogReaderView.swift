import SwiftUI
import TFKManagerCore

struct LogReaderView: View {
    @Environment(AppModel.self) private var model

    @State private var log = SystemLogCatalog.names[0]
    @State private var severityIndex = 0
    @State private var rowCount = 100
    @State private var search = ""
    @State private var page = 1
    @State private var rows: [LogEntry] = []
    @State private var total: UInt64?
    @State private var loadedPages = 0
    @State private var isLoading = false
    @State private var statusMessage: String?
    @State private var autoRefresh = false
    @State private var exportURL: URL?

    private var scansAll: Bool { SystemLogCatalog.scansAll(log) }

    private var filteredRows: [LogEntry] {
        guard scansAll, !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return rows
        }
        return rows.filter { $0.matches(search) }
    }

    private var pageCount: UInt64 {
        guard let total else { return UInt64(max(loadedPages, 1)) }
        let count = UInt64(max(rowCount, 1))
        return max((total + count - 1) / count, 1)
    }

    private var hasNext: Bool {
        if let total { return UInt64(page) * UInt64(rowCount) < total }
        return rows.count == rowCount
    }

    var body: some View {
        List {
            controlsSection
            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: "info.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            entriesSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Systemlog")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task {
            await load(page: 1)
        }
        .task(id: autoRefresh) {
            guard autoRefresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                await load(page: 1)
            }
        }
    }

    // MARK: - Controls

    private var controlsSection: some View {
        Section {
            Picker("Protokoll", selection: $log) {
                ForEach(SystemLogCatalog.names, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            .onChange(of: log) { _, _ in
                page = 1
                rows = []
                total = nil
                Task { await load(page: 1) }
            }

            Picker("Schweregrad", selection: $severityIndex) {
                ForEach(Array(SystemLogCatalog.severities.enumerated()), id: \.offset) { index, value in
                    Text(severityLabel(value)).tag(index)
                }
            }
            .onChange(of: severityIndex) { _, _ in
                Task { await load(page: 1) }
            }

            Picker("Zeilen", selection: $rowCount) {
                ForEach(SystemLogCatalog.rowCounts, id: \.self) { count in
                    Text(verbatim: "\(count)").tag(count)
                }
            }
            .onChange(of: rowCount) { _, _ in
                Task { await load(page: 1) }
            }

            HStack(spacing: 8) {
                TextField(
                    scansAll ? String(localized: "Geladene Zeilen filtern") : String(localized: "Suchbegriff"),
                    text: $search
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    if !scansAll { Task { await load(page: 1) } }
                }
                if !search.isEmpty {
                    Button {
                        search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Suche löschen"))
                }
            }
        } footer: {
            if scansAll {
                Text("Die Firewall würde für eine Suche in diesem Protokoll die ganze Datei durchsuchen und läuft in ein Zeitlimit. Deshalb werden nur die geladenen Zeilen gefiltert.")
            } else {
                Text("Der Suchbegriff wird auf der Firewall gesucht.")
            }
        }
    }

    private var entriesSection: some View {
        Section {
            if rows.isEmpty && isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Protokoll wird geladen…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if filteredRows.isEmpty {
                Text(scansAll && !search.isEmpty ? String(localized: "Keine geladenen Zeilen passen zum Filter.") : String(localized: "Keine Protokolleinträge geladen."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(filteredRows.enumerated()), id: \.offset) { _, entry in
                    entryRow(entry)
                }
            }
        } header: {
            Text("Einträge")
        } footer: {
            if scansAll && !search.isEmpty {
                Text(verbatim: "\(filteredRows.count) \(String(localized: "von")) \(rows.count) \(String(localized: "geladenen Zeilen passen"))")
            }
        }
    }

    private func entryRow(_ entry: LogEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.line)
                .font(.caption.monospaced())
                .textSelection(.enabled)
            HStack(spacing: 6) {
                Text(entry.timestamp)
                if !entry.severity.isEmpty {
                    Text(verbatim: "·")
                    Text(entry.severity)
                        .foregroundStyle(color(for: entry.severity))
                }
                if !entry.process.isEmpty {
                    Text(verbatim: "·")
                    Text(entry.process)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let exportURL {
                ShareLink(item: exportURL) {
                    Label("Protokoll exportieren", systemImage: "square.and.arrow.up")
                }
            }
            Menu {
                Button("Neu laden", systemImage: "arrow.clockwise") {
                    Task { await load(page: page) }
                }
                Button("Vorherige Seite", systemImage: "chevron.backward") {
                    Task { await load(page: 1) }
                }
                .disabled(page <= 1 || isLoading)
                Button("Nächste Seite", systemImage: "chevron.forward") {
                    Task { await load(page: page + 1) }
                }
                .disabled(!hasNext || isLoading)
                Toggle("Automatisch aktualisieren", isOn: $autoRefresh)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    // MARK: - Loading

    private func load(page target: Int) async {
        #if DEBUG
        if model.connection == nil && ProcessInfo.processInfo.arguments.contains("-demoLog") {
            rows = Self.demoEntries
            total = UInt64(Self.demoEntries.count)
            statusMessage = nil
            writeExport()
            return
        }
        #endif
        guard let api = model.connection?.api else {
            statusMessage = String(localized: "Zum Lesen der Protokolle ist eine direkte Verbindung zur Firewall nötig.")
            return
        }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let severity = severityIndex == 0 ? "" : SystemLogCatalog.severities[severityIndex]
        do {
            let reply = try await api.loadLog(
                log,
                page: target,
                count: rowCount,
                severity: severity,
                search: search
            )
            rows = reply.entries
            total = reply.total
            page = target
            loadedPages = target
            statusMessage = nil
            writeExport()
        } catch {
            statusMessage = AppModel.message(for: error)
        }
    }

    private func writeExport() {
        let document = SystemLogCSV.document(filteredRows)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(log)-log.csv")
        do {
            try Data(document.utf8).write(to: url, options: .atomic)
            exportURL = filteredRows.isEmpty ? nil : url
        } catch {
            exportURL = nil
        }
    }

    private func severityLabel(_ value: String) -> String {
        guard value != "any" else { return String(localized: "Beliebig") }
        return value
    }

    #if DEBUG
    private static let demoEntries: [LogEntry] = [
        LogEntry(timestamp: "2026-12-16T12:02:11+01:00", severity: "Notice", process: "dhcpd", line: "DHCPACK on 10.20.0.112 to aa:bb:cc:00:11:23 (schueler-ipad-04) via lan"),
        LogEntry(timestamp: "2026-12-16T12:01:58+01:00", severity: "Error", process: "dhcpd", line: "DHCPDISCOVER from aa:bb:cc:00:11:99 via lan: no free leases"),
        LogEntry(timestamp: "2026-12-16T11:58:40+01:00", severity: "Warning", process: "dhcpd", line: "ICMP Echo reply while lease 10.20.0.105 is valid."),
        LogEntry(timestamp: "2026-12-16T11:55:02+01:00", severity: "Informational", process: "dhcpd", line: "DHCPREQUEST for 10.20.0.121 from aa:bb:cc:00:11:24 via lan")
    ]
    #endif

    private func color(for severity: String) -> Color {
        switch severity.lowercased() {
        case "emergency", "alert", "critical", "error": .red
        case "warning": .orange
        default: .secondary
        }
    }
}

#Preview {
    NavigationStack {
        LogReaderView()
    }
    .environment(AppModel())
}
