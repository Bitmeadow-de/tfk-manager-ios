import SwiftUI
import TFKManagerCore
import UniformTypeIdentifiers

private enum RemoteInventorySourceKind: String, CaseIterable, Identifiable {
    case iserv
    case file
    case paste

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iserv: "IServ"
        case .file: L10n.s("CSV-Datei")
        case .paste: L10n.s("Einfügen")
        }
    }
}

private struct RemoteReviewRequest: Identifiable {
    let id = UUID()
    let network: String
    let payload: RemoteInventorySourcePayload
}

struct InventoryView: View {
    @Environment(AppModel.self) private var model

    // Shared
    @State private var network: String = LeaseNetwork.green.rawValue
    @State private var query = ""

    // Direct mode
    @State private var filter: InventoryStatus?
    @State private var importRole: InventoryStore.Role?
    @State private var showsIgnored = false
    @State private var showsBulk = false
    @State private var selected: InventoryComparisonRow?

    // Remote mode
    @State private var remoteSource: RemoteInventorySourceKind = .iserv
    @State private var remotePasteText = ""
    @State private var remoteCSVData: Data?
    @State private var remoteFileName: String?
    @State private var remoteCompare: RemoteInventoryCompareResponse?
    @State private var remotePayload: RemoteInventorySourcePayload?
    @State private var remoteIsComparing = false
    @State private var remoteCompareError: String?
    @State private var remoteIgnoredAcknowledged = true
    @State private var remoteFilterStatus: String?
    @State private var remoteShowsIgnored = false
    @State private var remoteSelectedEntry: RemoteInventoryEntry?
    @State private var showsRemoteFileImporter = false
    @State private var remoteReviewRequest: RemoteReviewRequest?

    var body: some View {
        List {
            if model.isRemoteMode {
                remoteContent
            } else {
                directContent
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Inventarabgleich")
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Name, IP oder MAC suchen")
        )
        .toolbar { toolbar }
        .fileImporter(
            isPresented: Binding(
                get: { !model.isRemoteMode && importRole != nil },
                set: { if !$0 { importRole = nil } }
            ),
            allowedContentTypes: [.commaSeparatedText, .plainText, .text],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .fileImporter(
            isPresented: $showsRemoteFileImporter,
            allowedContentTypes: [.commaSeparatedText, .plainText, .text, .data],
            allowsMultipleSelection: false
        ) { result in
            handleRemoteFileImport(result)
        }
        .sheet(item: $selected) { row in
            InventoryDetailView(row: row)
        }
        .sheet(isPresented: $showsIgnored) {
            ignoredSheet
        }
        .sheet(isPresented: $showsBulk) {
            BulkReviewView(network: network)
        }
        .sheet(item: $remoteReviewRequest) { request in
            RemoteBulkReviewView(network: request.network, payload: request.payload)
        }
        .sheet(item: $remoteSelectedEntry) { entry in
            RemoteInventoryDetailView(entry: entry)
        }
        .sheet(isPresented: $remoteShowsIgnored) {
            remoteIgnoredSheet
        }
        .onAppear {
            ensureNetworkSelection()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demoBulk") {
                showsBulk = true
            }
            #endif
        }
        .onChange(of: model.availableNetworks) { _, _ in
            ensureNetworkSelection()
        }
        .onChange(of: network) { _, _ in
            if model.isRemoteMode {
                resetRemoteCompare()
            }
        }
    }

    private func ensureNetworkSelection() {
        let networks = model.availableNetworks
        if !networks.contains(network) {
            network = networks.first ?? ""
        }
    }

    // MARK: - Direct mode

    private var rows: [InventoryComparisonRow] {
        model.inventoryRows(for: network)
    }

    private var actionableCount: Int {
        rows.count { [.added, .conflict, .missing].contains($0.status) }
    }

    private var visibleRows: [InventoryComparisonRow] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            if let filter, row.status != filter { return false }
            guard !needle.isEmpty else { return true }
            return row.entry.name.localizedCaseInsensitiveContains(needle)
                || row.entry.ip.localizedCaseInsensitiveContains(needle)
                || row.entry.mac.localizedCaseInsensitiveContains(needle)
        }
    }

    @ViewBuilder
    private var directContent: some View {
        directSourceSection
        if let message = model.writeMessage {
            Section {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.green)
            }
        }
        if let message = model.inventoryError {
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        directSummarySection
        directRowsSection
    }

    private var directSourceSection: some View {
        Section {
            Picker("Netz", selection: $network) {
                ForEach(model.availableNetworks, id: \.self) { label in
                    Text(label).tag(label)
                }
            }
            .pickerStyle(.segmented)

            sourceRow(role: .incoming, title: L10n.s("Eingehendes Inventar"))
            sourceRow(role: .existing, title: L10n.s("Aktuelle Reservierungen"))
        } footer: {
            if model.inventorySource(for: network, role: .incoming) == nil {
                Text("Ohne Eingehendes Inventar wird nur der vorhandene Bestand angezeigt.")
            }
        }
    }

    @ViewBuilder
    private func sourceRow(role: InventoryStore.Role, title: String) -> some View {
        let imported = model.inventorySource(for: network, role: role)
        let existing = model.existingInventory(for: network)
        let active = role == .incoming ? imported : existing
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let active {
                    Text(verbatim: "\(active.name) · \(active.rows.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Nicht geladen")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                importRole = role
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(role == .incoming ? Text("Eingehendes Inventar laden") : Text("Aktuelle Reservierungen laden"))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if imported != nil {
                Button("Löschen", role: .destructive) {
                    model.clearInventory(network: network, role: role)
                }
            }
        }
    }

    @ViewBuilder
    private var directSummarySection: some View {
        let summary = InventoryComparison.summary(rows)
        let ignored = model.inventorySource(for: network, role: .incoming)?.ignored ?? []
        if !summary.isEmpty || !ignored.isEmpty {
            Section {
                if !summary.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip(title: L10n.s("Alle"), count: rows.count, status: nil)
                            ForEach(summary, id: \.status) { item in
                                chip(
                                    title: InventoryStatusStyle.label(item.status),
                                    count: item.count,
                                    status: item.status
                                )
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                if !ignored.isEmpty {
                    Button {
                        showsIgnored = true
                    } label: {
                        Label {
                            Text(L10nF("{} ignorierte CSV-Zeilen", "\(ignored.count)"))
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                    }
                }
                if actionableCount > 0 {
                    Button {
                        showsBulk = true
                    } label: {
                        Label("Stapel prüfen…", systemImage: "checklist")
                            .font(.footnote.weight(.medium))
                    }
                }
            }
        }
    }

    private func chip(title: String, count: Int, status: InventoryStatus?) -> some View {
        let isOn = filter == status
        return Button {
            filter = isOn ? nil : status
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Text(verbatim: "\(count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                isOn ? InventoryStatusStyle.color(status).opacity(0.25) : Color.secondary.opacity(0.12),
                in: Capsule()
            )
            .foregroundStyle(isOn ? InventoryStatusStyle.color(status) : Color.primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var directRowsSection: some View {
        if rows.isEmpty {
            Section {
                Text("Noch kein Inventar geladen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if visibleRows.isEmpty {
            Section {
                ContentUnavailableView.search(text: query)
            }
        } else {
            Section {
                ForEach(visibleRows) { row in
                    Button {
                        selected = row
                    } label: {
                        InventoryRowView(row: row)
                    }
                    .tint(.primary)
                }
            } footer: {
                Text(verbatim: "\(visibleRows.count) / \(rows.count)")
            }
        }
    }

    // MARK: - Remote mode

    @ViewBuilder
    private var remoteContent: some View {
        remoteSourceSection
        if let message = model.writeMessage {
            Section {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.green)
            }
        }
        if remoteIsComparing {
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Bestand wird geladen…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        if let error = remoteCompareError, !error.isEmpty {
            Section {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        if let compare = remoteCompare {
            remoteSourcesSection(compare)
            remoteSummarySection(compare)
            remoteRowsSection(compare)
        } else if !remoteIsComparing && remoteCompareError == nil {
            Section {
                Text("Noch kein Inventar geladen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var remoteSourceSection: some View {
        Section {
            Picker("Netz", selection: $network) {
                ForEach(model.availableNetworks, id: \.self) { label in
                    Text(label).tag(label)
                }
            }
            .pickerStyle(.segmented)

            Picker("Quelle", selection: $remoteSource) {
                ForEach(RemoteInventorySourceKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .disabled(remoteIsComparing)

            switch remoteSource {
            case .iserv:
                Button {
                    Task { await compareRemoteIServ() }
                } label: {
                    Label("Aus IServ importieren", systemImage: "arrow.down.doc")
                }
                .disabled(remoteIsComparing || model.remoteNetworkIndex(for: network) == nil)
            case .file:
                Button {
                    showsRemoteFileImporter = true
                } label: {
                    Label("CSV öffnen…", systemImage: "folder")
                }
                .disabled(remoteIsComparing)
                if let remoteFileName {
                    HStack {
                        Text(remoteFileName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Inventar vergleichen") {
                            Task { await compareRemoteFile() }
                        }
                        .font(.caption)
                        .disabled(remoteIsComparing || model.remoteNetworkIndex(for: network) == nil)
                    }
                }
            case .paste:
                TextEditor(text: $remotePasteText)
                    .frame(minHeight: 110)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    Task { await compareRemotePaste() }
                } label: {
                    Label("Zeilen importieren", systemImage: "square.and.arrow.down")
                }
                .disabled(remoteIsComparing || remotePasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || model.remoteNetworkIndex(for: network) == nil)
            }
        } header: {
            Text("Eingehendes Inventar")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Inventar-CSV mit den Reservierungen auf dem TFK Router vergleichen, Unterschiede prüfen und als einen Stapel anwenden.")
                Text("Durch Semikolon getrennte CSV mit den Spalten Name, IP und MAC.")
            }
        }
    }

    private func remoteSourcesSection(_ compare: RemoteInventoryCompareResponse) -> some View {
        Section {
            remoteSourceSummaryRow(
                title: L10n.s("Eingehendes Inventar"),
                label: compare.incoming?.label ?? (compare.incoming?.source == "iserv" ? "IServ" : L10n.s("CSV-Datei")),
                count: compare.incoming?.count,
                filtered: compare.incoming?.filtered
            )
            remoteSourceSummaryRow(
                title: L10n.s("Aktuelle Reservierungen"),
                label: compare.existing?.label ?? "OPNsense",
                count: compare.existing?.count,
                filtered: nil
            )
        } footer: {
            if let filtered = compare.incoming?.filtered, filtered > 0 {
                Text(L10nF("{} nicht in diesem Netz", "\(filtered)"))
            }
        }
    }

    private func remoteSourceSummaryRow(title: String, label: String, count: Int?, filtered: Int?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(verbatim: "\(label)\(count.map { " · \($0)" } ?? "")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func remoteSummarySection(_ compare: RemoteInventoryCompareResponse) -> some View {
        let allEntries = compare.entries ?? []
        let summary = (compare.summary ?? []).filter { $0.count > 0 }
        let ignored = compare.ignored ?? []
        Section {
            if !summary.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        remoteChip(title: L10n.s("Alle"), count: allEntries.count, token: nil)
                        ForEach(Array(summary.enumerated()), id: \.offset) { _, item in
                            remoteChip(
                                title: RemoteInventoryLabels.status(item.status),
                                count: item.count,
                                token: item.status
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            if !ignored.isEmpty {
                Button {
                    remoteShowsIgnored = true
                } label: {
                    Label {
                        Text(L10nF("{} ignorierte CSV-Zeilen", "\(ignored.count)"))
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                }
                Toggle("Ich habe die ignorierten Zeilen geprüft. Mit gültigen Leases fortfahren.", isOn: $remoteIgnoredAcknowledged)
                    .font(.footnote)
            }
            if remoteActionableCount(compare) > 0 {
                Button {
                    openRemoteReview()
                } label: {
                    Label("Stapel prüfen…", systemImage: "checklist")
                        .font(.footnote.weight(.medium))
                }
                .disabled(remotePayload == nil || (!ignored.isEmpty && !remoteIgnoredAcknowledged))
            }
        }
    }

    private func remoteChip(title: String, count: Int, token: String?) -> some View {
        let isOn = remoteFilterStatus == token
        return Button {
            remoteFilterStatus = isOn ? nil : token
        } label: {
            HStack(spacing: 5) {
                Text(title)
                Text(verbatim: "\(count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                isOn ? RemoteInventoryLabels.color(token).opacity(0.25) : Color.secondary.opacity(0.12),
                in: Capsule()
            )
            .foregroundStyle(isOn ? RemoteInventoryLabels.color(token) : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func remoteActionableCount(_ compare: RemoteInventoryCompareResponse) -> Int {
        (compare.entries ?? []).count { ["added", "conflict", "missing"].contains($0.status) }
    }

    private func sortedRemoteEntries(_ compare: RemoteInventoryCompareResponse) -> [RemoteInventoryEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = (compare.entries ?? []).filter { entry in
            if let status = remoteFilterStatus, entry.status != status { return false }
            guard !needle.isEmpty else { return true }
            return entry.lease.name.localizedCaseInsensitiveContains(needle)
                || entry.lease.ip.localizedCaseInsensitiveContains(needle)
                || entry.lease.mac.localizedCaseInsensitiveContains(needle)
        }
        return filtered.sorted { lhs, rhs in
            let left = IPv4Address(lhs.lease.ip)?.rawValue ?? UInt32.max
            let right = IPv4Address(rhs.lease.ip)?.rawValue ?? UInt32.max
            if left != right { return left < right }
            return lhs.id < rhs.id
        }
    }

    @ViewBuilder
    private func remoteRowsSection(_ compare: RemoteInventoryCompareResponse) -> some View {
        let all = compare.entries ?? []
        let visible = sortedRemoteEntries(compare)
        if all.isEmpty {
            Section {
                Text("Keine Änderungen nötig.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if visible.isEmpty {
            Section {
                ContentUnavailableView.search(text: query)
            }
        } else {
            Section {
                ForEach(visible) { entry in
                    Button {
                        remoteSelectedEntry = entry
                    } label: {
                        RemoteInventoryRowView(entry: entry)
                    }
                    .tint(.primary)
                }
            } footer: {
                Text(verbatim: "\(visible.count) / \(all.count)")
            }
        }
    }

    private func resetRemoteCompare() {
        remoteCompare = nil
        remotePayload = nil
        remoteCompareError = nil
        remoteFilterStatus = nil
        remoteIgnoredAcknowledged = true
        remoteIsComparing = false
    }

    private func compareRemoteIServ() async {
        guard let index = model.remoteNetworkIndex(for: network) else {
            remoteCompareError = L10n.s("Netz nicht gefunden.")
            return
        }
        var payload = RemoteInventorySourcePayload.iserv(network: index)
        payload.iface = model.remoteInterface(at: index)
        await runRemoteCompare(payload: payload)
    }

    private func compareRemoteFile() async {
        guard let index = model.remoteNetworkIndex(for: network) else {
            remoteCompareError = L10n.s("Netz nicht gefunden.")
            return
        }
        guard let data = remoteCSVData else {
            showsRemoteFileImporter = true
            return
        }
        var payload = RemoteInventorySourcePayload.csvData(data, network: index, label: remoteFileName)
        payload.iface = model.remoteInterface(at: index)
        await runRemoteCompare(payload: payload)
    }

    private func compareRemotePaste() async {
        guard let index = model.remoteNetworkIndex(for: network) else {
            remoteCompareError = L10n.s("Netz nicht gefunden.")
            return
        }
        let text = remotePasteText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var payload = RemoteInventorySourcePayload.csvText(text, network: index, label: L10n.s("Eingefügte CSV"))
        payload.iface = model.remoteInterface(at: index)
        await runRemoteCompare(payload: payload)
    }

    private func runRemoteCompare(payload: RemoteInventorySourcePayload) async {
        guard !remoteIsComparing else { return }
        remoteIsComparing = true
        remoteCompareError = nil
        defer { remoteIsComparing = false }
        do {
            let response = try await model.remoteCompareInventory(payload)
            guard !Task.isCancelled else { return }
            remoteCompare = response
            remotePayload = payload
            remoteIgnoredAcknowledged = (response.ignored ?? []).isEmpty
            remoteFilterStatus = nil
        } catch is CancellationError {
            return
        } catch {
            remoteCompare = nil
            remotePayload = nil
            remoteCompareError = AppModel.message(for: error)
        }
    }

    private func openRemoteReview() {
        guard let payload = remotePayload else { return }
        remoteReviewRequest = RemoteReviewRequest(network: network, payload: payload)
    }

    private var remoteIgnoredSheet: some View {
        NavigationStack {
            List {
                ForEach(Array((remoteCompare?.ignored ?? []).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            .navigationTitle(L10n.s("ignorierte CSV-Zeilen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schließen") { remoteShowsIgnored = false }
                }
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if model.isRemoteMode {
                Menu {
                    Button("Leases vom TFK Router laden", systemImage: "arrow.clockwise") {
                        Task { await model.refreshLeases() }
                    }
                    .disabled(model.isLoadingLeases)
                    if remoteActionableCountIfLoaded > 0 {
                        Button("Stapel prüfen…", systemImage: "checklist") {
                            openRemoteReview()
                        }
                        .disabled(remotePayload == nil || !remoteIgnoredAcknowledged)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            } else {
                Menu {
                    Button("Eingehendes Inventar laden…", systemImage: "square.and.arrow.down") {
                        importRole = .incoming
                    }
                    Button("Aktuelle Reservierungen laden…", systemImage: "tray.and.arrow.down") {
                        importRole = .existing
                    }
                    if model.inventorySource(for: network, role: .incoming) != nil {
                        Button("Eingehendes Inventar löschen", systemImage: "trash", role: .destructive) {
                            model.clearInventory(network: network, role: .incoming)
                        }
                    }
                    if model.inventorySource(for: network, role: .existing) != nil {
                        Button("Aktuelle Reservierungen löschen", systemImage: "trash", role: .destructive) {
                            model.clearInventory(network: network, role: .existing)
                        }
                    }
                    if actionableCount > 0 {
                        Button("Stapel prüfen…", systemImage: "checklist") {
                            showsBulk = true
                        }
                    }
                    Divider()
                    Button("Leases vom TFK Router laden", systemImage: "arrow.clockwise") {
                        Task { await model.refreshLeases() }
                    }
                    .disabled(model.connection == nil || model.isLoadingLeases)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private var remoteActionableCountIfLoaded: Int {
        guard let compare = remoteCompare else { return 0 }
        return remoteActionableCount(compare)
    }

    private var ignoredSheet: some View {
        NavigationStack {
            List {
                let ignored = model.inventorySource(for: network, role: .incoming)?.ignored ?? []
                ForEach(Array(ignored.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "\(L10n.s("Zeile")) \(row.line)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if row.reason.hasPrefix("invalid IP") || row.reason.hasPrefix("invalid MAC") {
                            Text(row.reason)
                                .font(.footnote)
                        } else if let field = row.reason.components(separatedBy: "missing: ").last {
                            Text(L10nF("Felder fehlen: {}", field))
                                .font(.footnote)
                        } else {
                            Text(row.reason)
                                .font(.footnote)
                        }
                        Text(row.raw)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("ignorierte CSV-Zeilen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schließen") { showsIgnored = false }
                }
            }
        }
    }

    // MARK: - Import

    private func handleImport(_ result: Result<[URL], Error>) {
        guard let role = importRole else { return }
        importRole = nil
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let text = InventoryCSV.decode(try Data(contentsOf: url)) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            model.importInventory(text, name: url.lastPathComponent, network: network, role: role)
        } catch {
            model.inventoryError = AppModel.message(for: error)
        }
    }

    private func handleRemoteFileImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let bytes = try Data(contentsOf: url)
            remoteCSVData = bytes
            remoteFileName = url.lastPathComponent
            Task { await compareRemoteFile() }
        } catch {
            remoteCompareError = AppModel.message(for: error)
        }
    }
}

// MARK: - Remote row views & status labels

enum RemoteInventoryLabels {
    static func status(_ token: String) -> String {
        switch token {
        case "added": L10n.s("Neu")
        case "conflict": L10n.s("Konflikt")
        case "duplicate": L10n.s("Doppelt")
        case "missing": L10n.s("Nur in TFK")
        case "same": L10n.s("Unverändert")
        default: token
        }
    }

    static func color(_ token: String?) -> Color {
        switch token {
        case "added": .green
        case "conflict": .red
        case "duplicate": .orange
        case "missing": .blue
        default: .secondary
        }
    }
}

struct RemoteInventoryRowView: View {
    let entry: RemoteInventoryEntry

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if entry.lease.name.isEmpty {
                    Text("Ohne Namen")
                        .foregroundStyle(.secondary)
                } else {
                    Text(entry.lease.name)
                }
                Text(verbatim: "\(entry.lease.ip) · \(entry.lease.mac)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(RemoteInventoryLabels.status(entry.status))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(RemoteInventoryLabels.color(entry.status).opacity(0.15), in: Capsule())
                .foregroundStyle(RemoteInventoryLabels.color(entry.status))
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
    }
}

struct RemoteInventoryDetailView: View {
    let entry: RemoteInventoryEntry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Name", value: entry.lease.name.isEmpty ? L10n.s("Ohne Namen") : entry.lease.name)
                    LabeledContent("IP", value: entry.lease.ip)
                    LabeledContent("MAC", value: entry.lease.mac)
                    LabeledContent("Status", value: RemoteInventoryLabels.status(entry.status))
                }
                if let matches = entry.matches, !matches.isEmpty {
                    Section("Vorhandene Reservierung") {
                        ForEach(Array(matches.enumerated()), id: \.offset) { _, match in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(match.name.isEmpty ? L10n.s("Ohne Namen") : match.name)
                                Text(verbatim: "\(match.ip) · \(match.mac)")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Eintrag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
        }
    }
}

enum InventoryStatusStyle {
    static func label(_ status: InventoryStatus) -> String {
        switch status {
        case .incoming: L10n.s("Eingehend")
        case .existing: L10n.s("Vorhanden")
        case .added: L10n.s("Neu")
        case .conflict: L10n.s("Konflikt")
        case .same: L10n.s("Unverändert")
        case .duplicate: L10n.s("Doppelt")
        case .missing: L10n.s("Nur in TFK")
        }
    }

    static func color(_ status: InventoryStatus?) -> Color {
        switch status {
        case .added: .green
        case .conflict: .red
        case .duplicate: .orange
        case .missing: .blue
        case .same, .incoming, .existing, .none: .secondary
        }
    }
}

#Preview {
    NavigationStack {
        InventoryView()
    }
    .environment(AppModel())
}
