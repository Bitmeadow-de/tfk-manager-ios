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
    private var isRemote: Bool { model.isRemoteMode }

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

    private var remoteLogs: [String] {
        model.remoteLogSortedNames()
    }

    private var remoteReadableCount: Int {
        SystemLogCatalog.names.count { name in
            switch model.remoteLogProbes[name] ?? .unchecked {
            case .readable, .empty: true
            case .unreadable, .unchecked: false
            }
        }
    }

    private var remoteProbeCounts: (readable: Int, empty: Int, unreadable: Int) {
        var readable = 0
        var empty = 0
        var unreadable = 0
        for name in SystemLogCatalog.names {
            switch model.remoteLogProbes[name] ?? .unchecked {
            case .readable: readable += 1
            case .empty: empty += 1
            case .unreadable: unreadable += 1
            case .unchecked: break
            }
        }
        return (readable, empty, unreadable)
    }

    var body: some View {
        List {
            controlsSection
            if isRemote {
                probeSection
            }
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
            if isRemote {
                if !model.remoteLogProbeCompleted && !model.remoteLogProbing {
                    await model.probeRemoteLogs()
                }
                selectFirstAvailableRemoteLog()
                if remoteReadableCount > 0 && !model.remoteLogIsUnreadable(log) {
                    await load(page: 1)
                }
            } else {
                await load(page: 1)
            }
        }
        .task(id: autoRefresh) {
            guard autoRefresh else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                if isRemote && (model.remoteLogIsUnreadable(log) || remoteReadableCount == 0) { continue }
                await load(page: 1)
            }
        }
    }

    private func selectFirstAvailableRemoteLog() {
        guard isRemote else { return }
        if model.remoteLogIsUnreadable(log) || (model.remoteLogProbes[log] ?? .unchecked) == .unchecked {
            let sorted = remoteLogs
            if let first = sorted.first(where: { !model.remoteLogIsUnreadable($0) }) {
                if first != log {
                    log = first
                }
            }
        }
    }

    private func remoteLogTitle(_ name: String) -> String {
        switch model.remoteLogProbes[name] ?? .unchecked {
        case .empty:
            return "\(name) (\(L10n.s("Leer")))"
        case .unreadable:
            return "\(name) · \(L10n.s("Nicht lesbar"))"
        case .readable, .unchecked:
            return name
        }
    }

    // MARK: - Controls

    private var controlsSection: some View {
        Section {
            if isRemote {
                Menu {
                    ForEach(remoteLogs, id: \.self) { name in
                        Button {
                            selectRemoteLog(name)
                        } label: {
                            Text(remoteLogTitle(name))
                        }
                        .disabled(model.remoteLogIsUnreadable(name))
                    }
                } label: {
                    HStack {
                        Text("Log")
                        Spacer()
                        Text(remoteLogTitle(log))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Picker("Log", selection: $log) {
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
                    scansAll ? L10n.s("Geladene Zeilen filtern") : L10n.s("Suchbegriff"),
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
                Text("Die Suche in diesem Log auf dem TFK Router dauert zu lange, daher wird nur die geladene Seite gefiltert.")
            } else {
                Text("Wird beim Laden des Logs auf dem TFK Router gesucht.")
            }
        }
    }

    private func selectRemoteLog(_ name: String) {
        guard !model.remoteLogIsUnreadable(name) else { return }
        guard name != log else { return }
        log = name
        page = 1
        rows = []
        total = nil
        statusMessage = nil
        exportURL = nil
        Task { await load(page: 1) }
    }

    @ViewBuilder
    private var probeSection: some View {
        Section {
            if model.remoteLogProbing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10nF(
                        "Logzugriff wird geprüft ({}/{})…",
                        "\(model.remoteLogProbeProgress)",
                        "\(SystemLogCatalog.names.count)"
                    ))
                    .font(.footnote)
                }
            } else {
                let counts = remoteProbeCounts
                Text(L10nF(
                    "{} lesbar · {} leer · {} nicht lesbar",
                    "\(counts.readable)",
                    "\(counts.empty)",
                    "\(counts.unreadable)"
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
                if model.remoteLogProbeCompleted && remoteReadableCount == 0 {
                    Text("Dieses Konto kann keine Logdateien lesen.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let error = model.remoteLogProbeError, !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Button {
                    Task {
                        await model.probeRemoteLogs()
                        selectFirstAvailableRemoteLog()
                        if remoteReadableCount > 0 && !model.remoteLogIsUnreadable(log) {
                            await load(page: 1)
                        }
                    }
                } label: {
                    Label(
                        model.remoteLogProbeCompleted ? "Zugriff erneut prüfen" : "Zugriff prüfen",
                        systemImage: "checkmark.shield"
                    )
                }
            }
        } footer: {
            Text("Die Zugriffsprüfung liest pro Log eine Zeile, nacheinander.")
        }
    }

    private var entriesSection: some View {
        Section {
            if rows.isEmpty && isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Wird geladen…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if isRemote && model.remoteLogProbeCompleted && remoteReadableCount == 0 {
                Text("Keine Logeinträge geladen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if filteredRows.isEmpty {
                Text(scansAll && !search.isEmpty ? L10n.s("Keine geladenen Zeilen passen zum Filter.") : L10n.s("Keine Logeinträge geladen."))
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
                Text(verbatim: "\(filteredRows.count) \(L10n.s("von")) \(rows.count) \(L10n.s("geladenen Zeilen passen"))")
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
                    Label("CSV exportieren…", systemImage: "square.and.arrow.up")
                }
            }
            Menu {
                Button("Neu laden", systemImage: "arrow.clockwise") {
                    Task { await load(page: page) }
                }
                Button("◀ Zurück", systemImage: "chevron.backward") {
                    Task { await load(page: max(page - 1, 1)) }
                }
                .disabled(page <= 1 || isLoading)
                Button("Weiter ▶", systemImage: "chevron.forward") {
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
        if model.isDemo {
            rows = Self.demoEntries
            total = UInt64(Self.demoEntries.count)
            statusMessage = nil
            writeExport()
            return
        }
        if isRemote {
            guard !model.remoteLogIsUnreadable(log) else {
                rows = []
                total = nil
                statusMessage = nil
                exportURL = nil
                return
            }
            guard !isLoading else { return }
            isLoading = true
            defer { isLoading = false }
            let severity = severityIndex == 0 ? "" : SystemLogCatalog.severities[severityIndex]
            do {
                let reply = try await model.loadRemoteLog(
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
            } catch is CancellationError {
                return
            } catch {
                statusMessage = AppModel.message(for: error)
            }
            return
        }
        guard let api = model.connection?.api else {
            statusMessage = L10n.s("Zum Lesen der Logs ist eine direkte Verbindung zum TFK Router nötig.")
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
        guard value == "any" else { return value }
        return L10n.s("alle")
    }

    private static let demoEntries: [LogEntry] = [
        LogEntry(timestamp: "2026-12-16T12:02:11+01:00", severity: "Notice", process: "dhcpd", line: "DHCPACK on 10.20.0.112 to aa:bb:cc:00:11:23 (schueler-ipad-04) via lan"),
        LogEntry(timestamp: "2026-12-16T12:01:58+01:00", severity: "Error", process: "dhcpd", line: "DHCPDISCOVER from aa:bb:cc:00:11:99 via lan: no free leases"),
        LogEntry(timestamp: "2026-12-16T11:58:40+01:00", severity: "Warning", process: "dhcpd", line: "ICMP Echo reply while lease 10.20.0.105 is valid."),
        LogEntry(timestamp: "2026-12-16T11:55:02+01:00", severity: "Informational", process: "dhcpd", line: "DHCPREQUEST for 10.20.0.121 from aa:bb:cc:00:11:24 via lan")
    ]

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
