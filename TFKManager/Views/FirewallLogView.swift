import SwiftUI
import TFKManagerCore

struct FirewallLogView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    private var log: FirewallLogModel { model.firewall }

    private var isDemo: Bool { model.isDemo }
    private var isRemote: Bool { model.isRemoteMode }

    private var visibleEvents: [FirewallEvent] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return log.events.reversed().filter { event in
            log.filter.matches(event) && (needle.isEmpty || event.searchText.contains(needle))
        }
    }

    var body: some View {
        List {
            statusSection
            filterSection
            eventsSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("TFK-Router-Log")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            model.firewallScreenActive = true
            if isDemo && log.events.isEmpty {
                log.loadDemo()
            }
        }
        .onDisappear {
            model.firewallScreenActive = false
            log.stopIfRunning()
        }
    }

    // MARK: - Sections

    private var statusSection: some View {
        Section {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .font(.subheadline)
                Spacer()
                if let last = log.lastEventAt {
                    Text(last, style: .relative)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if case .retrying(_, let reason) = log.status {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if case .failed(let reason) = log.status {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if !isDemo {
                    if log.isRunning {
                        Button {
                            log.stop()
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
                Spacer()
                if !log.events.isEmpty {
                    Button(role: .destructive) {
                        if isDemo {
                            log.loadDemo()
                        } else {
                            log.clear()
                        }
                    } label: {
                        Label("Log leeren", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .font(.footnote)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if isDemo {
                    Text("Im Demo-Modus werden lokale Beispieldaten angezeigt, ohne Verbindung zum TFK Router.")
                } else if isRemote {
                    Text("Im Remote-Modus werden TFK-Router-Ereignisse in kurzen Abständen abgefragt statt über einen Live-Stream.")
                    Text("Ereignisse werden etwa alle 3 Sekunden abgefragt; zwischen zwei Abfragen können Ereignisse fehlen.")
                } else if model.connection == nil {
                    Text("Für das Live-Log ist eine direkte Verbindung zum TFK Router nötig.")
                }
                if !isDemo {
                    Text(verbatim: "\(log.events.count) / \(FirewallLogModel.limit) · \(L10n.s("insgesamt")) \(log.total)")
                }
            }
        }
    }

    private var filterSection: some View {
        Section {
            Picker("Filter", selection: Binding(
                get: { log.filter },
                set: { log.filter = $0 }
            )) {
                ForEach(FirewallLogFilter.allCases) { filter in
                    Text(filterLabel(filter)).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            TextField("TFK-Router-Ereignisse suchen", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    @ViewBuilder
    private var eventsSection: some View {
        Section {
            if log.events.isEmpty {
                Text("Noch keine TFK-Router-Ereignisse.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if visibleEvents.isEmpty {
                Text("Keine Ereignisse entsprechen diesen Filtern.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(visibleEvents) { event in
                    eventRow(event)
                }
            }
        } header: {
            Text("Ereignisse")
        }
    }

    private func eventRow(_ event: FirewallEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(actionLabel(event.action))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(actionColor(event.action).opacity(0.15), in: Capsule())
                    .foregroundStyle(actionColor(event.action))
                Text(event.timestamp)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !event.count.isEmpty {
                    Text(verbatim: "×\(event.count)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Text(verbatim: "\(event.source) → \(event.destination)")
                .font(.caption.monospaced())
            HStack(spacing: 4) {
                if !event.protocolName.isEmpty { Text(event.protocolName.uppercased()) }
                if !event.interface.isEmpty {
                    Text(verbatim: "·")
                    Text(event.interface)
                }
                if !event.direction.isEmpty {
                    Text(verbatim: "·")
                    Text(directionLabel(event.direction))
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if !event.label.isEmpty {
                Text(event.label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 1)
    }

    // MARK: - Labels

    private var statusText: String {
        if isDemo { return L10n.s("Demo-Daten") }
        switch log.status {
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
        switch log.status {
        case .streaming: return .green
        case .connecting, .retrying, .stale: return .orange
        case .failed: return .red
        default: return .secondary
        }
    }

    private func filterLabel(_ filter: FirewallLogFilter) -> String {
        switch filter {
        case .all: L10n.s("Alle")
        case .pass: L10n.s("Erlaubt")
        case .block: L10n.s("Blockiert")
        case .redirect: L10n.s("Umgeleitet")
        }
    }

    private func actionLabel(_ action: String) -> String {
        switch action {
        case "pass": L10n.s("Erlaubt")
        case "block", "drop": L10n.s("Blockiert")
        case "rdr": L10n.s("Umgeleitet")
        default: action
        }
    }

    private func actionColor(_ action: String) -> Color {
        switch action {
        case "pass": .green
        case "block", "drop": .red
        case "rdr": .blue
        default: .secondary
        }
    }

    private func directionLabel(_ direction: String) -> String {
        switch direction {
        case "in": L10n.s("eingehend")
        case "out": L10n.s("ausgehend")
        default: direction
        }
    }
}

#Preview {
    NavigationStack {
        FirewallLogView()
    }
    .environment(AppModel())
}
