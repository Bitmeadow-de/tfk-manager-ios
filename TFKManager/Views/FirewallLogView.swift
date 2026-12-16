import SwiftUI
import TFKManagerCore

struct FirewallLogView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    private var log: FirewallLogModel { model.firewall }

    private var isDemo: Bool { model.isDemo }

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
        .navigationTitle("Firewall-Log")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if isDemo && log.events.isEmpty {
                log.loadDemo()
            }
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
                            Label("Stream stoppen", systemImage: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            if let api = model.connection?.api {
                                log.start(api: api)
                            }
                        } label: {
                            Label("Live-Stream starten", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.connection == nil)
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
                        Label("Leeren", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .font(.footnote)
        } footer: {
            if isDemo {
                Text("Im Demo-Modus werden lokale Beispieldaten angezeigt, ohne Verbindung zur Firewall.")
            } else if model.connection == nil {
                Text("Für das Live-Log ist eine direkte Verbindung zur Firewall nötig.")
            } else {
                Text(verbatim: "\(log.events.count) / \(FirewallLogModel.limit) · \(String(localized: "insgesamt")) \(log.total)")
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
            TextField("Ereignisse durchsuchen", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    @ViewBuilder
    private var eventsSection: some View {
        Section {
            if log.events.isEmpty {
                Text("Noch keine Ereignisse.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if visibleEvents.isEmpty {
                Text("Keine Ereignisse passen zu diesen Filtern.")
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
        if isDemo { return String(localized: "Demo-Daten") }
        switch log.status {
        case .idle: return String(localized: "Noch nicht gestartet.")
        case .connecting: return String(localized: "Verbindung wird hergestellt…")
        case .streaming: return String(localized: "Live")
        case .retrying(let seconds, _): return String(localized: "Neuer Versuch in") + " \(seconds) s"
        case .stale: return String(localized: "Keine neuen Ereignisse, Verbindung wird erneuert…")
        case .stopped: return String(localized: "Gestoppt")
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
        case .all: String(localized: "Alle")
        case .pass: String(localized: "Pass")
        case .block: String(localized: "Block")
        case .redirect: String(localized: "Redirect")
        }
    }

    private func actionLabel(_ action: String) -> String {
        switch action {
        case "pass": String(localized: "Pass")
        case "block", "drop": String(localized: "Block")
        case "rdr": String(localized: "Redirect")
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
        case "in": String(localized: "eingehend")
        case "out": String(localized: "ausgehend")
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
