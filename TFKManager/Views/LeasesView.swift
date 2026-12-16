import SwiftUI
import TFKManagerCore

struct LeasesView: View {
    @Environment(AppModel.self) private var model
    @State private var searchText = ""
    @State private var showsRanges = false
    @State private var conversionTarget: Lease?
    @State private var showsSettings = false

    var body: some View {
        List {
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
            ForEach(displayedNetworks) { network in
                section(for: network)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Aktuelle Leases")
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Name, IP oder MAC")
        )
        .refreshable { await model.refreshLeases() }
        .task {
            if model.leases == nil { await model.refreshLeases() }
            #if DEBUG
            if conversionTarget == nil,
               ProcessInfo.processInfo.arguments.contains("-demoConversion") {
                conversionTarget = model.leases?.dynamicLeases.first
            }
            #endif
        }
        .overlay { overlay }
        .toolbar { toolbar }
        .sheet(isPresented: $showsRanges) {
            AddressRangesView(ranges: model.ranges)
        }
        .sheet(item: $conversionTarget) { lease in
            ConversionView(source: lease)
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView()
        }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayedNetworks: [LeaseNetwork] {
        guard isSearching else { return LeaseNetwork.allCases }
        return LeaseNetwork.allCases.filter { !visibleLeases(for: $0).isEmpty }
    }

    @ViewBuilder
    private func section(for network: LeaseNetwork) -> some View {
        let leases = visibleLeases(for: network)
        Section {
            if !isSearching {
                usageSummary(for: network)
            }
            if leases.isEmpty {
                Text("Keine Geräte in diesem Netz.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(leases) { lease in
                    LeaseRow(lease: lease)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if lease.kind == .dynamic {
                                Button {
                                    conversionTarget = lease
                                } label: {
                                    Label("Als statisch anlegen", systemImage: "pin")
                                }
                                .tint(.indigo)
                            }
                        }
                }
            }
        } header: {
            Text(network.rawValue)
        }
    }

    @ViewBuilder
    private func usageSummary(for network: LeaseNetwork) -> some View {
        if let usage = model.usage(for: network) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Auslastung")
                        .font(.subheadline)
                    Spacer()
                    Text(verbatim: "\(usage.percent) %")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(color(for: usage.level))
                }
                ProgressView(value: Double(usage.used), total: Double(max(usage.capacity, 1)))
                    .tint(color(for: usage.level))
                HStack(spacing: 4) {
                    Text(verbatim: "\(usage.used) / \(usage.capacity)")
                        .monospacedDigit()
                    Text("belegt")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(verbatim: "\(String(localized: "Statisch")) \(usage.statics) · \(String(localized: "Dynamisch")) \(usage.dynamic) · \(String(localized: "Frei")) \(usage.free)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let peak = model.peak(for: network), peak.used > 0 {
                    Text(verbatim: "\(String(localized: "Höchststand")): \(peak.used) · \(peak.at.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if usage.clashes > 0 {
                    Label {
                        Text(verbatim: "\(String(localized: "Reservierungskonflikte")): \(usage.clashes)")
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
                Label("Adressbereich festlegen", systemImage: "ruler")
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
                description: Text("Die Firewall hat keine Reservierungen oder dynamischen Leases geliefert.")
            )
        } else if isSearching && displayedNetworks.isEmpty {
            ContentUnavailableView.search(text: searchText)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button("Einstellungen", systemImage: "gearshape") {
                    showsSettings = true
                }
                Button("Adressbereiche", systemImage: "slider.horizontal.3") {
                    showsRanges = true
                }
                if let exportURL = model.usageExportURL {
                    ShareLink(item: exportURL) {
                        Label("Auslastung exportieren…", systemImage: "square.and.arrow.up")
                    }
                }
                Button("Abmelden", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    model.signOut()
                }
            } label: {
                Image(systemName: "person.crop.circle")
            }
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

    private func visibleLeases(for network: LeaseNetwork) -> [Lease] {
        guard let all = model.leases?.all else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = all.filter { lease in
            guard lease.network == network.rawValue else { return false }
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
