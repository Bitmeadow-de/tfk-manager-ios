import SwiftUI
import TFKManagerCore

struct BulkReviewView: View {
    let network: String

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var choices: [BulkChoice] = []
    @State private var baseline: [Lease] = []
    @State private var loaded = false
    @State private var dryRun = true
    @State private var confirmed = false
    @State private var lines: [String] = []
    @State private var isApplying = false
    @State private var cancelRequested = false

    private var selectedCount: Int {
        choices.filter(\.selected).count
    }

    private var batch: ReservationBatch {
        ReservationBatch.batch(network: network, choices: choices)
    }

    private var liveDestination: String {
        if let host = model.connection?.origin.host {
            return "\(host) · \(network)"
        }
        return "\(L10n.s("Demo-Modus")) · \(network)"
    }

    private var canRun: Bool {
        guard loaded && selectedCount > 0 && !isApplying else { return false }
        return dryRun || (confirmed && model.connection != nil)
    }

    var body: some View {
        NavigationStack {
            List {
                if choices.isEmpty {
                    Section {
                        Text("Keine Änderungen nötig.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    selectionSection
                    runSection
                    if !lines.isEmpty {
                        resultSection
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(L10nF("Statische Änderungen prüfen · {}", network))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isApplying ? L10n.s("Abbrechen") : L10n.s("Schließen")) {
                        if isApplying {
                            cancelRequested = true
                        } else {
                            dismiss()
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isApplying)
            .onAppear {
                model.beginReview()
                load()
            }
            .onDisappear { model.endReview() }
        }
    }

    // MARK: - Sections

    private var selectionSection: some View {
        Section {
            ForEach(verbGroups, id: \.verb) { group in
                HStack {
                    Text(verbTitle(group.verb))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    let selectable = group.indices.filter { choices[$0].blockers.isEmpty }
                    let allSelected = !selectable.isEmpty && selectable.allSatisfy { choices[$0].selected }
                    Button {
                        for index in selectable {
                            choices[index].selected = !allSelected
                        }
                        confirmed = false
                        lines = []
                    } label: {
                        Text(allSelected ? L10n.s("Alle abwählen") : L10n.s("Alle auswählen"))
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .disabled(isApplying || selectable.isEmpty)
                }
            }

            ForEach(choices.indices, id: \.self) { index in
                choiceRow(index)
            }
        } header: {
            Text("Änderungen")
        } footer: {
            Text("Hinzufügen legt neue Reservierungen an, Löschen löscht Reservierungen, die nicht mehr in der Eingehenden Liste stehen. Konflikte werden aktualisiert.")
        }
    }

    private var verbGroups: [(verb: BulkVerb, indices: [Int])] {
        BulkVerb.allCases.compactMap { verb in
            let indices = choices.indices.filter { choices[$0].operation.verb == verb }
            return indices.isEmpty ? nil : (verb, indices)
        }
    }

    private func choiceRow(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { choices[index].selected },
                set: {
                    choices[index].selected = $0
                    confirmed = false
                    lines = []
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choiceTitle(choices[index].operation))
                    Text(verbDescription(choices[index].operation))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(isApplying)
            ForEach(Array(choices[index].blockers.enumerated()), id: \.offset) { _, blocker in
                Text(verbatim: "⚠︎ " + L10nF("Diese Aktualisierung löscht außerdem {} · {} · {}", blocker.hostname, blocker.ip, blocker.mac))
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 1)
    }

    private var runSection: some View {
        Section {
            Toggle("Probelauf", isOn: $dryRun)
                .disabled(isApplying)
                .onChange(of: dryRun) { _, _ in
                    confirmed = false
                    lines = []
                }
            if !dryRun {
                Text(liveDestination)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Ich bestätige die ausgewählten Änderungen", isOn: $confirmed)
                    .disabled(isApplying || model.connection == nil)
            }
            Button(role: dryRun ? nil : .destructive) {
                Task { await run() }
            } label: {
                if isApplying {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Wird ausgeführt…")
                    }
                } else {
                    Text(dryRun ? L10n.s("Vorschau ausführen") : L10n.s("Ausgewählte Änderungen anwenden"))
                }
            }
            .disabled(!canRun)
        } footer: {
            if model.connection == nil {
                Text("Im Demo-Modus ist nur der Probelauf möglich.")
            } else {
                Text("Die Änderungen werden nacheinander auf den TFK Router geschrieben. Bei einem unklaren Ergebnis wird der Rest übersprungen.")
            }
        }
    }

    private var resultSection: some View {
        Section {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.caption.monospaced())
                    .foregroundStyle(color(for: line))
            }
        } header: {
            Text(dryRun ? "Vorschau" : "Ergebnis")
        }
    }

    // MARK: - Actions

    private func load() {
        guard !loaded else { return }
        let rows = model.inventoryRows(for: network)
        choices = ReservationBatch.choices(rows: rows, network: LeaseNetwork(rawValue: network) ?? .green)
        baseline = model.existingLeaseRows(for: network)
        loaded = true
    }

    private func run() async {
        let batch = batch
        if dryRun {
            do {
                try batch.validate(against: baseline)
            } catch let error as ReservationBatchError {
                lines = [L10nF("Vorprüfung hat den Stapel gestoppt: {}", describe(error))]
                return
            } catch {
                lines = [AppModel.message(for: error)]
                return
            }
            var preview = [
                "\(network) · \(batch.operations.count) \(L10n.s("geplante Änderungen"))"
            ]
            preview.append(contentsOf: batch.operations.map { "Probelauf · " + AppModel.describe(operationChange($0)) })
            lines = preview
            model.recordRun(preview)
            return
        }
        isApplying = true
        cancelRequested = false
        defer {
            isApplying = false
            confirmed = false
        }
        lines = await model.applyBatch(batch, baseline: baseline) { cancelRequested }
    }

    private func operationChange(_ operation: BulkOperation) -> ReservationChange {
        switch operation {
        case .add(let lease):
            ReservationChange(path: "add_static_lease", network: network, lease: lease)
        case .update(let old, let new):
            ReservationChange(path: "update_static_lease", network: network, lease: new, oldMAC: old.mac)
        case .delete(let lease):
            ReservationChange(path: "del_static_lease", network: network, lease: lease)
        }
    }

    // MARK: - Text

    private func verbTitle(_ verb: BulkVerb) -> String {
        switch verb {
        case .add: L10n.s("Hinzufügen")
        case .update: L10n.s("Aktualisieren")
        case .delete: L10n.s("Löschen")
        }
    }

    private func choiceTitle(_ operation: BulkOperation) -> String {
        switch operation {
        case .add(let lease), .delete(let lease):
            let name = lease.hostname.isEmpty ? L10n.s("Ohne Namen") : lease.hostname
            return "\(name) · \(lease.ip) · \(lease.mac)"
        case .update(let old, let new):
            let name = old.hostname.isEmpty ? (new.hostname.isEmpty ? L10n.s("Ohne Namen") : new.hostname) : old.hostname
            return "\(name) · \(old.ip) · \(old.mac) → \(new.ip) · \(new.mac)"
        }
    }

    private func verbDescription(_ operation: BulkOperation) -> String {
        switch operation {
        case .add: L10n.s("Neue Reservierung anlegen")
        case .update: L10n.s("Vorhandene Reservierung aktualisieren")
        case .delete: L10n.s("Reservierung auf dem TFK Router löschen")
        }
    }

    private func describe(_ error: ReservationBatchError) -> String {
        switch error {
        case .staleReservation(let name, let ip):
            return L10n.s("Reservierung geändert: ") + "\(name) · \(ip)"
        case .duplicateMAC(let mac):
            return L10n.s("Mehrere Reservierungen nutzen") + " \(mac)"
        case .conflict(let name, let key):
            return "\(name) " + L10n.s("kollidiert mit") + " \(key)"
        }
    }

    private func color(for line: String) -> Color {
        if line.hasPrefix("OK") || line.hasPrefix("Probelauf") { return .secondary }
        if line.hasPrefix(L10n.s("Abgelehnt")) || line.hasPrefix(L10n.s("Unbestätigt"))
            || line.hasPrefix(L10n.s("Vorprüfung hat den Stapel gestoppt")) {
            return .red
        }
        if line.hasPrefix(L10n.s("Abgebrochen")) || line.hasPrefix("Abgebrochen") { return .orange }
        return .primary
    }
}
