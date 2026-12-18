import SwiftUI
import TFKManagerCore

struct NetworkActivityView: View {
    @Environment(AppModel.self) private var model
    @State private var expanded: Set<UInt32> = []
    @State private var expandedRemote: Set<String> = []
    @State private var remoteReport: RemoteActivityAnalysisResponse?
    @State private var remoteLoading = false
    @State private var remoteError: String?

    private var firewall: FirewallLogModel { model.firewall }
    private var isDemo: Bool { model.isDemo }
    private var isRemote: Bool { model.isRemoteMode }

    private var report: NetworkAnalysisReport {
        NetworkAnalysis.analyze(
            statics: model.leases?.staticReservations ?? [],
            dynamics: model.leases?.dynamicLeases ?? [],
            events: firewall.events
        )
    }

    var body: some View {
        List {
            streamSection
            if isRemote {
                remoteContent
            } else {
                let report = report
                localInsightsSection(report)
                localSegmentsSection(report)
                localDevicesSection(report)
                localUnknownSection(report)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Netzwerkaktivität")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isRemote {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await analyzeRemote() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(remoteLoading)
                    .accessibilityLabel("Aktualisieren")
                }
            }
        }
        .refreshable {
            if isRemote { await analyzeRemote() }
        }
        .onAppear {
            model.firewallScreenActive = true
            if isDemo && firewall.events.isEmpty {
                firewall.loadDemo()
            }
            if !isDemo, !firewall.isRunning,
               firewall.status == .idle || firewall.status == .stopped {
                model.startFirewallLog()
            }
        }
        .task {
            if isRemote {
                await analyzeRemote()
            }
        }
        .onDisappear {
            model.firewallScreenActive = false
            firewall.stopIfRunning()
        }
    }

    private func analyzeRemote() async {
        guard isRemote, !remoteLoading else { return }
        remoteLoading = true
        remoteError = nil
        defer { remoteLoading = false }
        do {
            let response = try await model.analyzeRemoteActivity()
            guard !Task.isCancelled else { return }
            remoteReport = response
        } catch is CancellationError {
            return
        } catch {
            remoteError = AppModel.message(for: error)
        }
    }

    // MARK: - Stream section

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
                            Label(isRemote ? "Abfrage stoppen" : "Stream stoppen", systemImage: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            model.startFirewallLog()
                        } label: {
                            Label(isRemote ? "Abfrage starten" : "Live-Stream starten", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRemote ? !model.isRemoteMode : model.connection == nil)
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
                Text("Im Demo-Modus werden lokale Beispieldaten ausgewertet, ohne Verbindung zum TFK Router.")
            } else if isRemote {
                Text("Im Remote-Modus werden TFK-Router-Ereignisse in kurzen Abständen abgefragt statt über einen Live-Stream.")
            } else {
                Text(verbatim: "\(L10n.s("Ausgewertete Ereignisse")): \(report.observedEvents) · \(L10n.s("Neueste zuerst im Firewall-Log"))")
            }
        }
    }

    // MARK: - Local analysis (direct/demo)

    @ViewBuilder
    private func localInsightsSection(_ report: NetworkAnalysisReport) -> some View {
        let topUnknown = report.unknownAddresses.first
        if let topUnknown, topUnknown.blocked >= 5 {
            Section {
                Label {
                    Text(L10nF(
                        "Unbekannte private Adresse {} tauchte in {} blockierten Ereignissen auf.",
                        topUnknown.ip.description,
                        "\(topUnknown.blocked)"
                    ))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        }
        Section {
            Text(L10nF(
                "{} statische Geräte ohne beobachtete TFK-Router-Aktivität",
                "\(report.inactiveStaticCount)"
            ))
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private func localSegmentsSection(_ report: NetworkAnalysisReport) -> some View {
        Section("Zustand der Segmente") {
            ForEach(report.segments) { segment in
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10nF(
                        "{} · {} von {} aktiv · {} Blockierungen · durchschnittliches Risiko {}",
                        segmentTitle(segment),
                        "\(segment.active)",
                        "\(segment.known)",
                        "\(segment.blocks)",
                        "\(segment.averageRisk)"
                    ))
                    .font(.subheadline)
                }
                .padding(.vertical, 1)
            }
        }
    }

    @ViewBuilder
    private func localDevicesSection(_ report: NetworkAnalysisReport) -> some View {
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
            Text(L10nF("Geräte nach Risiko ({})", "\(report.activeDevices.count)"))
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
                    Text(L10nF(
                        "{} · {} · Identitätssicherheit {}",
                        segmentTitle(report.segments[device.segment]),
                        device.mac.isEmpty ? "–" : device.mac,
                        confidenceLabel(device.confidence)
                    ))
                    Text(L10nF(
                        "{} erlaubt · {} blockiert · zuletzt gesehen {}",
                        "\(device.passed)",
                        "\(device.blocked)",
                        device.lastSeen
                    ))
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
                    Text(L10nF("TFK-Router-Nachweis: {} Blockierungen × 6 Punkte", "\(device.blocked)"))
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
    private func localUnknownSection(_ report: NetworkAnalysisReport) -> some View {
        if !report.unknownAddresses.isEmpty {
            Section("Unbekannte private Adressen") {
                ForEach(report.unknownAddresses.prefix(12)) { address in
                    Text(L10nF(
                        "{} · {} erlaubt · {} blockiert",
                        address.ip.description,
                        "\(address.passed)",
                        "\(address.blocked)"
                    ))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Remote analysis (server `activity/analyze`)

    @ViewBuilder
    private var remoteContent: some View {
        if remoteLoading && remoteReport == nil {
            Section {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Bestand wird geladen…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        if let error = remoteError, !error.isEmpty {
            Section {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                Button("Erneut versuchen") {
                    Task { await analyzeRemote() }
                }
            }
        }
        if let analysis = remoteReport {
            if let warning = analysis.unknownWarning, !warning.isEmpty {
                Section {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            Section {
                Text(L10nF(
                    "{} statische Geräte ohne beobachtete TFK-Router-Aktivität",
                    "\(analysis.inactiveStatic ?? 0)"
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            remoteSegmentsSection(analysis)
            remoteDevicesSection(analysis)
            remoteUnknownSection(analysis)
        } else if !remoteLoading && remoteError == nil {
            Section {
                Text("Noch keine Geräteaktivität beobachtet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func remoteSegmentsSection(_ analysis: RemoteActivityAnalysisResponse) -> some View {
        Section("Zustand der Segmente") {
            let segments = analysis.segments ?? []
            if segments.isEmpty {
                Text("Noch keine Geräteaktivität beobachtet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    Text(L10nF(
                        "{} · {} von {} aktiv · {} Blockierungen · durchschnittliches Risiko {}",
                        segment.label ?? "–",
                        "\(segment.active ?? 0)",
                        "\(segment.known ?? 0)",
                        "\(segment.blocks ?? 0)",
                        "\(segment.avgRisk ?? 0)"
                    ))
                    .font(.subheadline)
                    .padding(.vertical, 1)
                }
            }
        }
    }

    @ViewBuilder
    private func remoteDevicesSection(_ analysis: RemoteActivityAnalysisResponse) -> some View {
        let devices = analysis.devices ?? []
        Section {
            if devices.isEmpty {
                Text("Noch keine Geräteaktivität beobachtet.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(devices) { device in
                    remoteDeviceRow(device)
                }
            }
        } header: {
            Text(L10nF("Geräte nach Risiko ({})", "\(devices.count)"))
        }
    }

    private func remoteDeviceRow(_ device: RemoteActivityDevice) -> some View {
        let isExpanded = expandedRemote.contains(device.id)
        let risk = device.risk ?? 0
        let displayName: String = {
            if let name = device.name, !name.isEmpty { return name }
            if let mac = device.mac, !mac.isEmpty { return mac }
            return device.ip ?? "–"
        }()
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if isExpanded { expandedRemote.remove(device.id) } else { expandedRemote.insert(device.id) }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName)
                            .font(.subheadline.weight(.medium))
                        Text(verbatim: "\(device.ip ?? "–") · \(device.segmentLabel ?? "–")")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: "\(L10n.s("Risiko")) \(risk)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(riskColor(risk).opacity(0.15), in: Capsule())
                        .foregroundStyle(riskColor(risk))
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    let mac = device.mac?.isEmpty == false ? device.mac! : "–"
                    let confidence = remoteConfidenceLabel(device.confidence)
                    Text(L10nF(
                        "{} · {} · Identitätssicherheit {}",
                        device.segmentLabel ?? "–",
                        mac,
                        confidence
                    ))
                    Text(L10nF(
                        "{} erlaubt · {} blockiert · zuletzt gesehen {}",
                        "\(device.pass ?? 0)",
                        "\(device.block ?? 0)",
                        device.last ?? "–"
                    ))
                    if let destinations = device.destinations, !destinations.isEmpty {
                        Text(L10n.s("Blockierte Ziele") + ":")
                            .fontWeight(.medium)
                        let sorted = destinations.sorted { ($0.count ?? 0) > ($1.count ?? 0) }
                        ForEach(Array(sorted.prefix(5).enumerated()), id: \.offset) { _, destination in
                            Text(verbatim: "• \(destination.ip ?? "–") · \(destination.count ?? 0)×")
                        }
                    }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func remoteUnknownSection(_ analysis: RemoteActivityAnalysisResponse) -> some View {
        let unknown = analysis.unknown ?? []
        if !unknown.isEmpty {
            Section("Unbekannte private Adressen") {
                ForEach(unknown.prefix(12)) { address in
                    Text(L10nF(
                        "{} · {} erlaubt · {} blockiert",
                        address.ip ?? "–",
                        "\(address.pass ?? 0)",
                        "\(address.block ?? 0)"
                    ))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Text

    private var statusText: String {
        if isDemo { return L10n.s("Demo-Daten") }
        switch firewall.status {
        case .idle: return L10n.s("Noch nicht gestartet.")
        case .connecting: return isRemote ? L10n.s("Abfrage läuft") : L10n.s("Verbinde…")
        case .streaming: return isRemote ? L10n.s("Abfrage läuft") : L10n.s("Live")
        case .retrying(let seconds, _):
            return isRemote
                ? L10nF("TFK-Router-Abfrage fehlgeschlagen. Neuer Versuch in {} s.", "\(seconds)")
                : L10n.s("Neuer Versuch in") + " \(seconds) s"
        case .stale:
            return isRemote
                ? L10n.s("Keine neuen TFK-Router-Ereignisse empfangen.")
                : L10n.s("TFK-Router-Stream veraltet")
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
        case .high: L10n.s("hoch")
        case .medium: L10n.s("mittel")
        case .low: L10n.s("niedrig")
        }
    }

    private func remoteConfidenceLabel(_ confidence: String?) -> String {
        switch confidence?.lowercased() {
        case "high": L10n.s("hoch")
        case "medium": L10n.s("mittel")
        case "low": L10n.s("niedrig")
        default: "–"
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
