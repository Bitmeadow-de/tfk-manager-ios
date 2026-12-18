import SwiftUI
import TFKManagerCore

struct ServicesView: View {
    @Environment(AppModel.self) private var model
    @State private var pendingAction: PendingServiceAction?

    struct PendingServiceAction: Identifiable {
        let id = UUID()
        let action: ServiceAction
        let service: ApplianceService
    }

    var body: some View {
        List {
            if let message = model.serviceMessage {
                Section {
                    Label(message, systemImage: "info.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            servicesSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Dienste")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refreshServices() }
        .task {
            if model.services == nil { await model.refreshServices() }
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
                    Text("Keine Dienste vorhanden.")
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
            VStack(alignment: .leading, spacing: 4) {
                Text("OPNsense-Dienste starten, neu starten und stoppen.")
                Text("Gesperrter oder zentraler Dienst: Stoppen ist gesperrt. Neu starten verwenden.")
            }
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
                if service.running && (service.locked || !service.canStop) {
                    Text("Gesperrter oder zentraler Dienst: Stoppen ist gesperrt. Neu starten verwenden.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(service.running ? L10n.s("läuft") : L10n.s("gestoppt"))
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
                    } else if action == .stop && service.running && (service.locked || !service.canStop) {
                        Button(actionLabel(action), role: .destructive) {}
                            .disabled(true)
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
        case .start: L10n.s("Starten")
        case .restart: L10n.s("Neu starten")
        case .stop: L10n.s("Stoppen")
        }
    }

    private func title(for pending: PendingServiceAction) -> String {
        let service = pending.service
        let descriptor = service.name.isEmpty
            ? (service.description.isEmpty ? service.id : service.description)
            : (service.name == service.id && !service.description.isEmpty ? service.description : service.name)
        switch pending.action {
        case .start:
            return L10nF("Dienst {} ({}) auf dem TFK Router starten?", service.id, descriptor)
        case .restart:
            return L10nF("Dienst {} ({}) auf dem TFK Router neu starten?", service.id, descriptor)
        case .stop:
            return L10nF("Dienst {} ({}) auf dem TFK Router stoppen?", service.id, descriptor)
        }
    }

    private func message(for pending: PendingServiceAction) -> String {
        let name = pending.service.name.isEmpty ? pending.service.id : pending.service.name
        switch pending.action {
        case .start: return L10nF("{} wird auf dem TFK Router gestartet.", name)
        case .restart: return L10nF("{} wird auf dem TFK Router neu gestartet. Verbindungen können kurz abbrechen.", name)
        case .stop: return L10nF("{} wird auf dem TFK Router gestoppt. Dienste, die den Dienst nutzen, sind nicht mehr erreichbar.", name)
        }
    }
}

#Preview {
    NavigationStack {
        ServicesView()
    }
    .environment(AppModel())
}
