import SwiftUI
import TFKManagerCore

struct NetworkActivityView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded: Set<UInt32> = []

    private var firewall: FirewallLogModel { model.firewall }

    private var report: NetworkAnalysisReport {
        NetworkAnalysis.analyze(
            statics: model.leases?.staticReservations ?? [],
            dynamics: model.leases?.dynamicLeases ?? [],
            events: firewall.events
        )
    }

    private var isDemo: Bool { model.isDemo }

    var body: some View {
        let report = report
        List {
            streamSection
            insightsSection(report)
            segmentsSection(report)
            devicesSection(report)
            unknownSection(report)
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Netzwerkaktivität")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if isDemo && firewall.events.isEmpty {
                firewall.loadDemo()
            }
            if model.connection != nil, !firewall.isRunning,
               firewall.status == .idle || firewall.status == .stopped {
                if let api = model.connection?.api {
                    firewall.start(api: api)
                }
            }
        }
    }

    // MARK: - Sections

    private var streamSection: some View {
        Section {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .font(.subheadline)
                Spacer()
                if !isDemo {
                    if firewall.isRunning {
                        Button {
                            firewall.stop()
                        } label: {
                            Label("Stream stoppen", systemImage: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            if let api = model.connection?.api {
                                firewall.start(api: api)
                            }
                        } label: {
                            Label("Live-Stream starten", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.connection == nil)
                    }
                }
            }
            .font(.footnote)
            if case .retrying(_, let reason) = firewall.status {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            if isDemo {
                Text("Im Demo-Modus werden lokale Beispieldaten ausgewertet, ohne Verbindung zur Firewall.")
            } else {
                Text(verbatim: "\(L10n.s("Ausgewertete Ereignisse")): \(report.observedEvents) · \(L10n.s("Neueste zuerst im Firewall-Log"))")
            }
        }
    }

    @ViewBuilder
    private func insightsSection(_ report: NetworkAnalysisReport) -> some View {
        let topUnknown = report.unknownAddresses.first
        if let topUnknown, topUnknown.blocked >= 5 {
            Section {
                Label {
                    Text(verbatim: "\(L10n.s("Unbekannte private Adresse")) \(topUnknown.ip) \(L10n.s("erschien in")) \(topUnknown.blocked) \(L10n.s("blockierten Ereignissen."))")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        }
        Section {
            Text(verbatim: "\(report.inactiveStaticCount) \(L10n.s("statische Geräte ohne beobachtete Firewall-Aktivität"))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func segmentsSection(_ report: NetworkAnalysisReport) -> some View {
        Section("Segmentstatus") {
            ForEach(report.segments) { segment in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(segmentTitle(segment))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if segment.blocks > 0 {
                            Text(verbatim: "\(segment.blocks) \(L10n.s("blockiert"))")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                        }
                    }
                    Text(verbatim: "\(segment.active) \(L10n.s("von")) \(segment.known) \(L10n.s("aktiv")) · \(L10n.s("Risiko")) ⌀ \(segment.averageRisk)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 1)
            }
        }
    }

    @ViewBuilder
    private func devicesSection(_ report: NetworkAnalysisReport) -> some View {
        Section {
            if report.activeDevices.isEmpty {
                Text("Noch keine Geräteaktivität beobachtet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.activeDevices) { device in
                    deviceRow(device, report: report)
                }
            }
        } header: {
            Text(verbatim: "\(L10n.s("Geräte nach Risiko")) (\(report.activeDevices.count))")
        }
    }

    private func deviceRow(_ device: DeviceRisk, report: NetworkAnalysisReport) -> some View {
        let isExpanded = expanded.contains(device.id)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if isExpanded { expanded.remove(device.id) } else { expanded.insert(device.id) }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName(device))
                            .font(.subheadline.weight(.medium))
                        Text(verbatim: "\(device.ip) · \(segmentTitle(report.segments[device.segment]))")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: "\(L10n.s("Risiko")) \(device.risk)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(riskColor(device.risk).opacity(0.15), in: Capsule())
                        .foregroundStyle(riskColor(device.risk))
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(L10n.s("Segment:")) \(segmentTitle(report.segments[device.segment])) · \(device.mac.isEmpty ? "–" : device.mac) · \(confidenceLabel(device.confidence))")
                    Text(verbatim: "\(device.passed) \(L10n.s("durchgelassen")) · \(device.blocked) \(L10n.s("blockiert")) · \(L10n.s("zuletzt")) \(device.lastSeen)")
                    if !device.blockedDestinations.isEmpty {
                        Text(L10n.s("Blockierte Ziele") + ":")
                            .fontWeight(.medium)
                        let peers = device.blockedDestinations.sorted {
                            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
                        }
                        ForEach(Array(peers.prefix(5).enumerated()), id: \.offset) { _, peer in
                            Text(verbatim: "• \(peer.key) · \(peer.value)×")
                        }
                    }
                    Text(verbatim: "\(L10n.s("Firewall-Belege:")) \(device.blocked) × 6 \(L10n.s("Punkte"))")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func unknownSection(_ report: NetworkAnalysisReport) -> some View {
        if !report.unknownAddresses.isEmpty {
            Section("Unbekannte private Adressen") {
                ForEach(report.unknownAddresses.prefix(12)) { address in
                    HStack {
                        Text(address.ip.description)
                            .font(.caption.monospaced())
                        Spacer()
                        Text(verbatim: "\(address.passed) \(L10n.s("durchgelassen")) · \(address.blocked) \(L10n.s("blockiert"))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Text

    private var statusText: String {
        if isDemo { return L10n.s("Demo-Daten") }
        switch firewall.status {
        case .idle: return L10n.s("Noch nicht gestartet.")
        case .connecting: return L10n.s("Verbindung wird hergestellt…")
        case .streaming: return L10n.s("Live")
        case .retrying(let seconds, _): return L10n.s("Neuer Versuch in") + " \(seconds) s"
        case .stale: return L10n.s("Keine neuen Ereignisse, Verbindung wird erneuert…")
        case .stopped: return L10n.s("Gestoppt")
        case .failed(let reason): return reason
        }
    }

    private var statusColor: Color {
        if isDemo { return .green }
        switch firewall.status {
        case .streaming: return .green
        case .connecting, .retrying, .stale: return .orange
        case .failed: return .red
        default: return .secondary
        }
    }

    private func segmentTitle(_ segment: SegmentHealth) -> String {
        (segment.isStatic ? L10n.s("Statisch") : L10n.s("Dynamisch"))
            + " " + segment.network
    }

    private func displayName(_ device: DeviceRisk) -> String {
        if device.ip.rawValue & 0xFF == 1 { return "TFK-Router" }
        if device.name.isEmpty { return device.mac.isEmpty ? device.ip.description : device.mac }
        return device.name
    }

    private func confidenceLabel(_ confidence: IdentityConfidence) -> String {
        switch confidence {
        case .high: L10n.s("hohe Identitätssicherheit")
        case .medium: L10n.s("mittlere Identitätssicherheit")
        case .low: L10n.s("geringe Identitätssicherheit")
        }
    }

    private func riskColor(_ risk: Int) -> Color {
        switch risk {
        case 20...: .red
        case 6...: .orange
        default: .secondary
        }
    }
}

#Preview {
    NavigationStack {
        NetworkActivityView()
    }
    .environment(AppModel())
}
