import SwiftUI
import TFKManagerCore

struct UpdatesView: View {
    @Environment(AppModel.self) private var model

    @State private var product: [ProductFact] = []
    @State private var changes: [PackageChange] = []
    @State private var configChanges: [ConfigChange] = []
    @State private var errors: [String] = []
    @State private var remoteProduct: [RemoteLabeledValue] = []
    @State private var selected = 0
    @State private var isLoading = false
    @State private var loaded = false

    var body: some View {
        List {
            if model.isDemo {
                Section {
                    Label("Demo-Modus – lokale Beispieldaten, keine Verbindung zum TFK Router.", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if !model.isRemoteMode && model.connection == nil && !model.isDemo {
                Section {
                    Text("Updates erfordern eine direkte OPNsense-Verbindung.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                if !errors.isEmpty {
                    Section {
                        ForEach(Array(errors.enumerated()), id: \.offset) { _, message in
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                systemSection

                Section {
                    Picker("Ansicht", selection: $selected) {
                        Text("Pakete").tag(0)
                        Text("Konfigurationsänderungen").tag(1)
                    }
                    .pickerStyle(.segmented)
                }

                if selected == 0 {
                    packagesSection
                } else {
                    configSection
                }

                if isLoading && !loaded {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Wird geladen…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading || (!model.isRemoteMode && model.connection == nil))
                .accessibilityLabel("Neu laden")
            }
        }
        .task {
            if model.isDemo {
                loadDemo()
            } else if model.isRemoteMode {
                if !loaded { await loadRemote() }
            } else if model.connection != nil && !loaded {
                await load()
            }
        }
        .refreshable {
            if model.isDemo { return }
            if model.isRemoteMode {
                await loadRemote()
            } else if model.connection != nil {
                await load()
            }
        }
    }

    private var systemSection: some View {
        Section {
            if model.isRemoteMode {
                if remoteProduct.isEmpty && changes.isEmpty {
                    if isLoading {
                        ProgressView()
                    } else {
                        Text("Nichts aufgezeichnet.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(Array(remoteProduct.enumerated()), id: \.offset) { _, item in
                        LabeledContent(remoteProductLabel(item.label), value: item.value)
                    }
                    if let last = changes.first {
                        LabeledContent("Letzte Paketänderung", value: last.time)
                    }
                }
            } else if product.isEmpty && changes.isEmpty {
                if isLoading {
                    ProgressView()
                } else {
                    Text("Nichts aufgezeichnet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(product) { fact in
                    LabeledContent(productLabel(fact.kind), value: fact.value)
                }
                if let last = changes.first {
                    LabeledContent("Letzte Paketänderung", value: last.time)
                }
            }
        } header: {
            Text("System")
        } footer: {
            if loaded && !(product.isEmpty && remoteProduct.isEmpty && changes.isEmpty) {
                Text(L10nF(
                    "{} Paketänderungen · {} Konfigurationsänderungen.",
                    "\(changes.count)",
                    "\(configChanges.count)"
                ))
            }
        }
    }

    private func remoteProductLabel(_ label: String) -> String {
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "version": L10n.s("Version")
        case "betriebszeit", "laufzeit", "uptime": L10n.s("Laufzeit")
        case "letzte konfigurationsänderung", "last config change": L10n.s("Letzte Konfigurationsänderung")
        default: label
        }
    }

    private var packagesSection: some View {
        Section {
            if changes.isEmpty {
                Text("Nichts aufgezeichnet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(changes) { change in
                    packageRow(change)
                }
            }
        } header: {
            Text("Pakete")
        } footer: {
            if !changes.isEmpty {
                Text(verbatim: "\(changes.count) \(L10n.s("Einträge"))")
            }
        }
    }

    private var configSection: some View {
        Section {
            if configChanges.isEmpty {
                Text("Nichts aufgezeichnet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(configChanges) { change in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(change.detail.isEmpty ? L10n.s("Ohne Beschreibung") : change.detail)
                            .font(.footnote)
                        Text(verbatim: "\(change.user) · \(change.time)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 1)
                }
            }
        } header: {
            Text("Konfigurationsänderungen")
        } footer: {
            if !configChanges.isEmpty {
                Text(verbatim: "\(configChanges.count) \(L10n.s("Einträge"))")
            }
        }
    }

    private func packageRow(_ change: PackageChange) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(change.package)
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                Text(kindLabel(change.kind))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(kindColor(change.kind).opacity(0.15), in: Capsule())
                    .foregroundStyle(kindColor(change.kind))
            }
            if !change.from.isEmpty || !change.to.isEmpty {
                Text(verbatim: "\(change.from) → \(change.to)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Text(change.time)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
    }

    private func productLabel(_ kind: ProductFact.Kind) -> String {
        switch kind {
        case .version: L10n.s("Version")
        case .uptime: L10n.s("Laufzeit")
        case .lastConfigChange: L10n.s("Letzte Konfigurationsänderung")
        }
    }

    private func kindLabel(_ kind: PackageChange.Kind) -> String {
        switch kind {
        case .upgraded: L10n.s("Aktualisiert")
        case .downgraded: L10n.s("Herabgestuft")
        case .installed: L10n.s("Installiert")
        case .removed: L10n.s("Entfernt")
        }
    }

    private func kindColor(_ kind: PackageChange.Kind) -> Color {
        switch kind {
        case .upgraded: .blue
        case .downgraded: .orange
        case .installed: .green
        case .removed: .red
        }
    }

    private func loadDemo() {
        product = [
            ProductFact(kind: .version, value: "OPNsense 24.7.12 (Demo)"),
            ProductFact(kind: .version, value: "FreeBSD 14.1-RELEASE (Demo)"),
            ProductFact(kind: .uptime, value: L10n.s("12 Tage, 3 Stunden")),
            ProductFact(kind: .lastConfigChange, value: "2026-12-16 11:42")
        ]
        changes = [
            PackageChange(time: "2026-12-16T08:15:00+01:00", package: "os-tfk-dhcp", kind: .upgraded, from: "1.0.2", to: "1.0.4"),
            PackageChange(time: "2026-12-15T19:03:00+01:00", package: "php82", kind: .upgraded, from: "8.2.27", to: "8.2.35_1"),
            PackageChange(time: "2026-12-14T10:20:00+01:00", package: "os-foo-1.2", kind: .removed, from: "", to: "")
        ]
        configChanges = [
            ConfigChange(time: "2026-12-16T11:42:00+01:00", user: "admin@10.20.0.1", detail: "/api/firewall/filter/add_rule made changes"),
            ConfigChange(time: "2026-12-15T09:10:00+01:00", user: "admin@10.20.0.1", detail: "Registered plugin \"os-tfk-base\".")
        ]
        errors = []
        loaded = true
    }

    private func loadRemote() async {
        guard model.isRemoteMode, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await model.loadRemoteUpdates()
            remoteProduct = response.product ?? []
            changes = RemotePayloadMapper.packageChanges(from: response.changes ?? [])
            configChanges = RemotePayloadMapper.configChanges(from: response.config ?? [])
            errors = response.errors ?? []
            loaded = true
        } catch is CancellationError {
            return
        } catch {
            errors = [AppModel.message(for: error)]
            loaded = true
        }
    }

    private func load() async {
        guard let api = model.connection?.api else { return }
        isLoading = true
        defer { isLoading = false }
        var newErrors: [String] = []

        var newProduct: [ProductFact]?
        do {
            let info = try await api.loadSystemInformation()
            let time = try await api.loadSystemTime()
            newProduct = try UpdatesParser.productFacts(infoData: info, timeData: time)
        } catch {
            newErrors.append(L10n.s("Version nicht lesbar: ") + AppModel.message(for: error))
        }

        var newChanges: [PackageChange]?
        var batches: [[LogEntry]] = []
        do {
            for phrase in ["upgraded", "downgraded", "installed"] {
                let reply = try await api.loadLog(
                    "pkg", page: 1, count: 500, severity: "", search: phrase
                )
                batches.append(reply.entries)
            }
            newChanges = UpdatesParser.packageChanges(batches: batches)
        } catch {
            newErrors.append(L10n.s("Paketprotokoll nicht lesbar: ") + AppModel.message(for: error))
        }

        var newConfig: [ConfigChange]?
        do {
            let reply = try await api.loadLog(
                "audit", page: 1, count: 500, severity: "", search: "changed configuration"
            )
            newConfig = UpdatesParser.configChanges(entries: reply.entries)
        } catch {
            newErrors.append(L10n.s("Konfigurationsverlauf nicht lesbar: ") + AppModel.message(for: error))
        }

        if let newProduct { product = newProduct }
        if let newChanges { changes = newChanges }
        if let newConfig { configChanges = newConfig }
        errors = newErrors
        loaded = true
    }
}

#Preview {
    NavigationStack {
        UpdatesView()
    }
    .environment(AppModel())
}
