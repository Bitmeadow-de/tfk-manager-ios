import SwiftUI
import TFKManagerCore

enum LeaseKindFilter: String, CaseIterable, Identifiable {
    case all
    case staticReservation
    case dynamic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: L10n.s("Alle")
        case .staticReservation: L10n.s("Statisch")
        case .dynamic: L10n.s("Dynamisch")
        }
    }

    func matches(_ lease: Lease) -> Bool {
        switch self {
        case .all: true
        case .staticReservation: lease.kind == .staticReservation
        case .dynamic: lease.kind == .dynamic
        }
    }
}

private struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct LeasesView: View {
    @Environment(AppModel.self) private var model
    @State private var searchText = ""
    @State private var showsRanges = false
    @State private var editor: LeaseEditor?
    @State private var deleteTarget: Lease?
    @State private var network: String = LeaseNetwork.green.rawValue
    @State private var kindFilter: LeaseKindFilter = .all
    @State private var exportedFile: ExportedFile?
    @State private var exportError: String?
    @State private var isExporting = false
    @State private var showsNetworks = false

    var body: some View {
        List {
            if let message = exportError {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            if let message = model.errorMessage, model.leases != nil {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            if let message = model.writeMessage {
                Section {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.green)
                }
            }
            if let message = model.writeError {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            networkNotice
            networkSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Aktuelle Leases")
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Name, IP oder MAC suchen")
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            filterBar
        }
        .refreshable { await model.refreshLeases() }
        .task {
            ensureNetworkSelection()
            if model.leases == nil { await model.refreshLeases() }
            #if DEBUG
            if editor == nil,
               ProcessInfo.processInfo.arguments.contains("-demoConversion") {
                editor = model.leases?.dynamicLeases.first.map(LeaseEditor.move)
            }
            if ProcessInfo.processInfo.arguments.contains("-demoBYOD") {
                network = LeaseNetwork.byod.rawValue
            }
            #endif
        }
        .onChange(of: model.availableNetworks) { _, _ in ensureNetworkSelection() }
        .onAppear { ensureNetworkSelection() }
        .overlay { overlay }
        .toolbar { toolbar }
        .sheet(isPresented: $showsRanges) {
            AddressRangesView()
        }
        .sheet(isPresented: $showsNetworks) {
            NetworkAssignmentView()
        }
        .sheet(item: $editor) { editor in
            ConversionView(editor: editor)
        }
        .confirmationDialog(
            "Dieses statische Lease auf dem TFK Router wirklich löschen?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { lease in
            Button("Lease löschen", role: .destructive) {
                Task { _ = await model.deleteReservation(lease) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { lease in
            Text(verbatim: "\(lease.hostname) · \(lease.ip) · \(lease.mac)")
        }
        .sheet(item: $exportedFile) { file in
            NavigationStack {
                VStack(spacing: 16) {
                    Label(file.url.lastPathComponent, systemImage: "tablecells")
                        .font(.headline)
                    Text("Auslastungsverlauf exportiert.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    ShareLink(item: file.url) {
                        Label("CSV exportieren…", systemImage: "square.and.arrow.up")
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                }
                .padding()
                .navigationTitle("Auslastungsverlauf exportieren…")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Schließen") { exportedFile = nil }
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private func ensureNetworkSelection() {
        let networks = model.availableNetworks
        if !networks.contains(network) {
            network = networks.first ?? ""
        }
    }

    // MARK: - Filters

    private var filterBar: some View {
        VStack(spacing: 8) {
            Picker("Netz", selection: $network) {
                ForEach(model.availableNetworks, id: \.self) { label in
                    Text(label).tag(label)
                }
            }
            .pickerStyle(.segmented)

            Picker("Typ", selection: $kindFilter) {
                ForEach(LeaseKindFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var totalInNetwork: Int {
        model.leases?.all.count { $0.network == network } ?? 0
    }

    private var visibleLeases: [Lease] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = (model.leases?.all ?? []).filter { lease in
            guard lease.network == network, kindFilter.matches(lease) else { return false }
            guard !query.isEmpty else { return true }
            return lease.hostname.localizedCaseInsensitiveContains(query)
                || lease.ip.localizedCaseInsensitiveContains(query)
                || lease.mac.localizedCaseInsensitiveContains(query)
        }
        return matches.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind == .staticReservation }
            let left = IPv4Address(lhs.ip)?.rawValue ?? UInt32.max
            let right = IPv4Address(rhs.ip)?.rawValue ?? UInt32.max
            if left != right { return left < right }
            return lhs.hostname.localizedCaseInsensitiveCompare(rhs.hostname) == .orderedAscending
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private var networkNotice: some View {
        if !model.isRemoteMode, model.leases != nil, let networks = model.routerNetworks {
            if !networks.confirmed {
                assignmentNotice(L10n.s("Die Netze konnten auf dem TFK Router nicht automatisch erkannt werden. Änderungen sind gesperrt, bis die Zuordnung bestätigt ist."), warning: true)
            } else if !networks.ambiguous.isEmpty {
                assignmentNotice(L10nF("Mehrere Schnittstellen passen zu: {}. Bitte die richtige auswählen.", names(networks.ambiguous)), warning: true)
            } else if !networks.missing.isEmpty {
                assignmentNotice(L10nF("Auf dem TFK Router nicht gefunden: {}", names(networks.missing)), warning: false)
            }
        }
    }

    private func names(_ networks: [LeaseNetwork]) -> String {
        networks.map(\.rawValue).joined(separator: ", ")
    }

    private func assignmentNotice(_ text: String, warning: Bool) -> some View {
        Section {
            Text(text)
                .font(.footnote)
                .foregroundStyle(warning ? Color.orange : Color.secondary)
            Button("Netze zuordnen…") { showsNetworks = true }
        }
    }

    @ViewBuilder
    private var networkSection: some View {
        let leases = visibleLeases
        Section {
            if !isSearching {
                usageSummary(for: network)
            }
            if leases.isEmpty {
                Text(emptyMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(leases) { lease in
                    LeaseRow(lease: lease)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) { actions(for: lease) }
                        .contextMenu { actions(for: lease) }
                }
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(network)
                Spacer()
                Text(verbatim: "\(leases.count) \(L10n.s("Einträge"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            if !leases.isEmpty, leases.count != totalInNetwork {
                Text(verbatim: "\(leases.count) \(L10n.s("von")) \(totalInNetwork)")
            }
        }
    }

    @ViewBuilder
    private func actions(for lease: Lease) -> some View {
        if lease.kind == .dynamic {
            Button {
                editor = .move(lease)
            } label: {
                Label("In statisch umwandeln", systemImage: "pin")
            }
            .tint(.indigo)
        } else {
            Button(role: .destructive) {
                deleteTarget = lease
            } label: {
                Label("Löschen", systemImage: "trash")
            }
            .tint(.red)
            Button {
                editor = .edit(lease)
            } label: {
                Label("Bearbeiten", systemImage: "pencil")
            }
            .tint(.indigo)
        }
    }

    private var emptyMessage: String {
        if isSearching || kindFilter != .all {
            return L10n.s("Keine Geräte passen zu Suche oder Filter.")
        }
        return L10n.s("Keine Geräte in diesem Netz.")
    }

    @ViewBuilder
    private func usageSummary(for network: String) -> some View {
        if let usage = model.poolSummary(for: network) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Auslastung der Adressbereiche")
                        .font(.subheadline)
                    Spacer()
                    Text(verbatim: "\(usage.percent) %")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(color(for: usage.level))
                }
                ProgressView(value: Double(usage.used), total: Double(max(usage.capacity, 1)))
                    .tint(color(for: usage.level))
                Text(L10nF(
                    "{} von {} Adressen belegt ({} %)",
                    "\(usage.used)",
                    "\(usage.capacity)",
                    "\(usage.percent)"
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(L10nF(
                    "{} statisch · {} dynamisch · {} frei · Bereich {} – {}",
                    "\(usage.statics)",
                    "\(usage.dynamic)",
                    "\(usage.capacity > usage.used ? usage.capacity - usage.used : 0)",
                    usage.start.isEmpty ? "–" : usage.start,
                    usage.end.isEmpty ? "–" : usage.end
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                if let peak = usage.peakUsed {
                    Text(L10nF(
                        "Höchststand: {} von {} am {}",
                        "\(peak)",
                        "\(usage.capacity)",
                        usage.peakLabel ?? "–"
                    ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if usage.clashes > 0 {
                    Label {
                        Text(verbatim: "\(L10n.s("Reservierungskonflikte")): \(usage.clashes)")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 2)
        } else {
            Button {
                showsRanges = true
            } label: {
                Label("Adressbereiche", systemImage: "ruler")
                    .font(.footnote)
            }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        if model.leases == nil {
            if model.isLoadingLeases {
                ProgressView("Leases werden geladen…")
            } else if let message = model.errorMessage {
                ContentUnavailableView {
                    Label("Keine Leases geladen", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Erneut versuchen") {
                        Task { await model.refreshLeases() }
                    }
                }
            }
        } else if let leases = model.leases, leases.all.isEmpty {
            ContentUnavailableView(
                "Keine Leases",
                systemImage: "network.slash",
                description: Text("Der TFK Router hat keine Reservierungen oder dynamischen Leases geliefert.")
            )
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button("Adressbereiche", systemImage: "slider.horizontal.3") {
                    showsRanges = true
                }
                if model.isRemoteMode {
                    Button {
                        exportRemoteUsage()
                    } label: {
                        Label("Auslastungsverlauf exportieren…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(isExporting)
                } else if let exportURL = model.usageExportURL {
                    ShareLink(item: exportURL) {
                        Label("Auslastungsverlauf exportieren…", systemImage: "square.and.arrow.up")
                    }
                }
                Button(role: .destructive) {
                    Task { await model.disconnectAction() }
                } label: {
                    Label(
                        model.isDemo ? L10n.s("Demo beenden") : L10n.s("Trennen"),
                        systemImage: "rectangle.portrait.and.arrow.right"
                    )
                }
            } label: {
                Image(systemName: "person.crop.circle")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                editor = .create(network: network)
            } label: {
                Image(systemName: "plus")
            }
            .disabled(model.leases == nil || model.isWriting)
            .accessibilityLabel("Neues statisches Lease anlegen")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                Task { await model.refreshLeases() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(model.isLoadingLeases)
            .accessibilityLabel("Aktualisieren")
        }
    }

    private func exportRemoteUsage() {
        guard !isExporting else { return }
        isExporting = true
        exportError = nil
        Task {
            defer { isExporting = false }
            do {
                let url = try await model.exportRemoteUsageCSV()
                exportedFile = ExportedFile(url: url)
            } catch {
                exportError = AppModel.message(for: error)
            }
        }
    }

    private func color(for level: NetworkUsage.Level) -> Color {
        switch level {
        case .normal: .green
        case .warning: .orange
        case .danger: .red
        }
    }
}

#Preview {
    NavigationStack {
        LeasesView()
    }
    .environment(AppModel())
}
