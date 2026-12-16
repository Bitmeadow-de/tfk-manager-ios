import SwiftUI
import TFKManagerCore
import UniformTypeIdentifiers

struct InventoryView: View {
    @Environment(AppModel.self) private var model

    @State private var network: LeaseNetwork = .green
    @State private var query = ""
    @State private var filter: InventoryStatus?
    @State private var importRole: InventoryStore.Role?
    @State private var showsIgnored = false
    @State private var showsBulk = false
    @State private var selected: InventoryComparisonRow?

    var body: some View {
        List {
            sourceSection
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
            summarySection
            rowsSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Inventarabgleich")
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Name, IP oder MAC")
        )
        .toolbar { toolbar }
        .fileImporter(
            isPresented: Binding(
                get: { importRole != nil },
                set: { if !$0 { importRole = nil } }
            ),
            allowedContentTypes: [.commaSeparatedText, .plainText, .text],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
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
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demoBulk") {
                showsBulk = true
            }
            #endif
        }
    }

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

    // MARK: - Sections

    private var sourceSection: some View {
        Section {
            Picker("Netz", selection: $network) {
                ForEach(LeaseNetwork.allCases) { network in
                    Text(network.rawValue).tag(network)
                }
            }
            .pickerStyle(.segmented)

            sourceRow(role: .incoming, title: "Soll (CSV)")
            sourceRow(role: .existing, title: "Ist (Bestand)")
        } footer: {
            if model.inventorySource(for: network, role: .incoming) == nil {
                Text("Ohne Soll-Liste wird nur der vorhandene Bestand angezeigt.")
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
            .accessibilityLabel(role == .incoming ? Text("Soll-Liste laden") : Text("Bestand laden"))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if imported != nil {
                Button("Entfernen", role: .destructive) {
                    model.clearInventory(network: network, role: role)
                }
            }
        }
    }

    @ViewBuilder
    private var summarySection: some View {
        let summary = InventoryComparison.summary(rows)
        let ignored = model.inventorySource(for: network, role: .incoming)?.ignored ?? []
        if !summary.isEmpty || !ignored.isEmpty {
            Section {
                if !summary.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip(title: String(localized: "Alle"), count: rows.count, status: nil)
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
                            Text(verbatim: "\(String(localized: "Übersprungene Zeilen")): \(ignored.count)")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    }
                }
                if actionableCount > 0 {
                    Button {
                        showsBulk = true
                    } label: {
                        Label("Änderungen prüfen…", systemImage: "checklist")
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
    private var rowsSection: some View {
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

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Soll-Liste laden…", systemImage: "square.and.arrow.down") {
                    importRole = .incoming
                }
                Button("Bestand laden…", systemImage: "tray.and.arrow.down") {
                    importRole = .existing
                }
                if model.inventorySource(for: network, role: .incoming) != nil {
                    Button("Soll-Liste entfernen", systemImage: "trash", role: .destructive) {
                        model.clearInventory(network: network, role: .incoming)
                    }
                }
                if model.inventorySource(for: network, role: .existing) != nil {
                    Button("Bestand entfernen", systemImage: "trash", role: .destructive) {
                        model.clearInventory(network: network, role: .existing)
                    }
                }
                if actionableCount > 0 {
                    Button("Änderungen prüfen…", systemImage: "checklist") {
                        showsBulk = true
                    }
                }
                Divider()
                Button("Leases von der Firewall laden", systemImage: "arrow.clockwise") {
                    Task { await model.refreshLeases() }
                }
                .disabled(model.connection == nil || model.isLoadingLeases)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }

    private var ignoredSheet: some View {
        NavigationStack {
            List {
                let ignored = model.inventorySource(for: network, role: .incoming)?.ignored ?? []
                ForEach(Array(ignored.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "\(String(localized: "Zeile")) \(row.line)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if row.reason.hasPrefix("invalid IP") || row.reason.hasPrefix("invalid MAC") {
                            Text(row.reason)
                                .font(.footnote)
                        } else if let field = row.reason.components(separatedBy: "missing: ").last {
                            Text(verbatim: "\(String(localized: "Fehlende Felder")): \(field)")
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
            .navigationTitle("Übersprungene Zeilen")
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
            let text = try String(contentsOf: url, encoding: .utf8)
            model.importInventory(text, name: url.lastPathComponent, network: network, role: role)
        } catch {
            model.inventoryError = AppModel.message(for: error)
        }
    }
}

enum InventoryStatusStyle {
    static func label(_ status: InventoryStatus) -> String {
        switch status {
        case .incoming: String(localized: "Soll")
        case .existing: String(localized: "Bestand")
        case .added: String(localized: "Neu")
        case .conflict: String(localized: "Konflikt")
        case .same: String(localized: "Unverändert")
        case .duplicate: String(localized: "Doppelt")
        case .missing: String(localized: "Nur im Bestand")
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
