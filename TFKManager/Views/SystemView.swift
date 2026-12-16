import SwiftUI
import TFKManagerCore

struct SystemView: View {
    @Environment(AppModel.self) private var model
    @State private var pendingAction: PendingServiceAction?
    @State private var showsLogReader = false
    @State private var showsFirewallLog = false
    @State private var showsActivity = false
    @State private var showsHistory = false
    @State private var showsSettings = false

    struct PendingServiceAction: Identifiable {
        let id = UUID()
        let action: ServiceAction
        let service: ApplianceService
    }

    var body: some View {
        List {
            Section {
                Button {
                    showsSettings = true
                } label: {
                    HStack {
                        Label("Einstellungen", systemImage: "gearshape")
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .tint(.primary)
            }

            if let message = model.serviceMessage {
                Section {
                    Label(message, systemImage: "info.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button {
                    showsLogReader = true
                } label: {
                    HStack {
                        Label("Protokolle lesen", systemImage: "doc.text.magnifyingglass")
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .tint(.primary)
                .navigationDestination(isPresented: $showsLogReader) {
                    LogReaderView()
                }
                Button {
                    showsFirewallLog = true
                } label: {
                    HStack {
                        Label("Firewall-Log (live)", systemImage: "shield.lefthalf.filled")
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .tint(.primary)
                .navigationDestination(isPresented: $showsFirewallLog) {
                    FirewallLogView()
                }
            } header: {
                Text("Protokolle")
            } footer: {
                Text("Kernprotokolle werden auf der Firewall gelesen. Das Firewall-Log zeigt Pass-, Block- und Redirect-Ereignisse live.")
            }

            Section {
                Button {
                    showsActivity = true
                } label: {
                    HStack {
                        Label("Netzwerkaktivität", systemImage: "waveform.path.ecg")
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .tint(.primary)
                .navigationDestination(isPresented: $showsActivity) {
                    NetworkActivityView()
                }
                Button {
                    showsHistory = true
                } label: {
                    HStack {
                        Label("Verlauf", systemImage: "clock.arrow.circlepath")
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .tint(.primary)
                .navigationDestination(isPresented: $showsHistory) {
                    HistoryView()
                }
            } header: {
                Text("Analyse")
            } footer: {
                Text("Verbindet Leases mit den Live-Ereignissen des Firewall-Logs: Aktivität je Segment, Risiko und unbekannte private Adressen. Der Verlauf zeigt aufgezeichnete Änderungen und Stapelergebnisse.")
            }

            servicesSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("System")
        .sheet(isPresented: $showsSettings) {
            SettingsView()
        }
        .refreshable { await model.refreshServices() }
        .task {
            if model.services == nil { await model.refreshServices() }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demoLog") {
                showsLogReader = true
            } else if ProcessInfo.processInfo.arguments.contains("-demoFirewall") {
                showsFirewallLog = true
            } else if ProcessInfo.processInfo.arguments.contains("-demoActivity") {
                showsActivity = true
            } else if ProcessInfo.processInfo.arguments.contains("-demoSettings") {
                showsSettings = true
            }
            #endif
        }
        .confirmationDialog(
            pendingAction.map { title(for: $0) } ?? "",
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingAction
        ) { pending in
            Button(actionLabel(pending.action), role: pending.action == .stop ? .destructive : nil) {
                Task { await model.performServiceAction(pending.action, on: pending.service) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: { pending in
            Text(message(for: pending))
        }
    }

    @ViewBuilder
    private var servicesSection: some View {
        Section {
            if let services = model.services {
                if services.isEmpty {
                    Text("Die Firewall hat keine Dienste gemeldet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(services) { service in
                        serviceRow(service)
                    }
                }
            } else if model.isLoadingServices {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Dienste werden geladen…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button("Dienste laden") {
                    Task { await model.refreshServices() }
                }
            }
        } header: {
            Text("Dienste")
        } footer: {
            Text("Dienste werden direkt auf der Firewall gestartet, neu gestartet oder gestoppt. Kern- und gesperrte Dienste lassen sich nur neu starten.")
        }
    }

    private func serviceRow(_ service: ApplianceService) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(service.name.isEmpty ? service.id : service.name)
                        .fontWeight(.medium)
                    if service.locked {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Gesperrt"))
                    }
                }
                if !service.description.isEmpty {
                    Text(service.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(service.running ? String(localized: "läuft") : String(localized: "gestoppt"))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    (service.running ? Color.green : Color.secondary).opacity(0.15),
                    in: Capsule()
                )
                .foregroundStyle(service.running ? Color.green : Color.secondary)
            Menu {
                ForEach(ServiceAction.allCases, id: \.rawValue) { action in
                    if action.isAvailable(service) {
                        Button(actionLabel(action), role: action == .stop ? .destructive : nil) {
                            pendingAction = PendingServiceAction(action: action, service: service)
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
            }
            .disabled(model.isActingOnService)
            .accessibilityLabel(Text("Aktionen"))
        }
    }

    private func actionLabel(_ action: ServiceAction) -> String {
        switch action {
        case .start: String(localized: "Starten")
        case .restart: String(localized: "Neu starten")
        case .stop: String(localized: "Stoppen")
        }
    }

    private func title(for pending: PendingServiceAction) -> String {
        let name = pending.service.name.isEmpty ? pending.service.id : pending.service.name
        switch pending.action {
        case .start: return String(localized: "Dienst starten?") + " (\(name))"
        case .restart: return String(localized: "Dienst neu starten?") + " (\(name))"
        case .stop: return String(localized: "Dienst stoppen?") + " (\(name))"
        }
    }

    private func message(for pending: PendingServiceAction) -> String {
        let name = pending.service.name.isEmpty ? pending.service.id : pending.service.name
        switch pending.action {
        case .start: return name + " " + String(localized: "wird auf der Firewall gestartet.")
        case .restart: return name + " " + String(localized: "wird auf der Firewall neu gestartet. Verbindungen können kurz abbrechen.")
        case .stop: return name + " " + String(localized: "wird auf der Firewall gestoppt. Dienste, die den Dienst nutzen, sind nicht mehr erreichbar.")
        }
    }
}

#Preview {
    NavigationStack {
        SystemView()
    }
    .environment(AppModel())
}
