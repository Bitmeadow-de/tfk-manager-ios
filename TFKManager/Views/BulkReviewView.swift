import SwiftUI
import TFKManagerCore

struct BulkReviewView: View {
    let network: LeaseNetwork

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
        ReservationBatch.batch(network: network.rawValue, choices: choices)
    }

    private var liveDestination: String {
        if let host = model.connection?.origin.host {
            return "\(host) · \(network.rawValue)"
        }
        return "\(String(localized: "Demo-Modus")) · \(network.rawValue)"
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
                        Text("Keine Änderungen nötig. Soll-Liste und Bestand stimmen überein.")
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
            .navigationTitle("Änderungen prüfen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isApplying ? String(localized: "Abbrechen") : String(localized: "Schließen")) {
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
                        Text(allSelected ? String(localized: "Alle abwählen") : String(localized: "Alle auswählen"))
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
            Text("Hinzufügen legt neue Reservierungen an, Entfernen löscht Reservierungen, die nicht mehr in der Soll-Liste stehen. Konflikte werden aktualisiert.")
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
                Text(verbatim: "⚠︎ " + String(localized: "Auswählen löscht auch") + " \(blocker.hostname) · \(blocker.ip) · \(blocker.mac)")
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
                Text(String(localized: "Ziel: ") + liveDestination)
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
                    Text(dryRun ? String(localized: "Vorschau ausführen") : String(localized: "Ausgewählte Änderungen anwenden"))
                }
            }
            .disabled(!canRun)
        } footer: {
            if model.connection == nil {
                Text("Im Demo-Modus ist nur der Probelauf möglich.")
            } else {
                Text("Die Änderungen werden nacheinander auf die Firewall geschrieben. Bei einem unklaren Ergebnis wird der Rest übersprungen.")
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
        choices = ReservationBatch.choices(rows: rows, network: network)
        baseline = model.existingLeaseRows(for: network)
        loaded = true
    }

    private func run() async {
        let batch = batch
        if dryRun {
            do {
                try batch.validate(against: baseline)
            } catch let error as ReservationBatchError {
                lines = [String(localized: "Vorprüfung gestoppt: ") + describe(error)]
                return
            } catch {
                lines = [AppModel.message(for: error)]
                return
            }
            var preview = [
                "\(network.rawValue) · \(batch.operations.count) \(String(localized: "geplante Änderungen"))"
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
            ReservationChange(path: "add_static_lease", network: network.rawValue, lease: lease)
        case .update(let old, let new):
            ReservationChange(path: "update_static_lease", network: network.rawValue, lease: new, oldMAC: old.mac)
        case .delete(let lease):
            ReservationChange(path: "del_static_lease", network: network.rawValue, lease: lease)
        }
    }

    // MARK: - Text

    private func verbTitle(_ verb: BulkVerb) -> String {
        switch verb {
        case .add: String(localized: "Hinzufügen")
        case .update: String(localized: "Aktualisieren")
        case .delete: String(localized: "Entfernen")
        }
    }

    private func choiceTitle(_ operation: BulkOperation) -> String {
        switch operation {
        case .add(let lease), .delete(let lease):
            let name = lease.hostname.isEmpty ? String(localized: "Ohne Namen") : lease.hostname
            return "\(name) · \(lease.ip) · \(lease.mac)"
        case .update(let old, let new):
            let name = old.hostname.isEmpty ? (new.hostname.isEmpty ? String(localized: "Ohne Namen") : new.hostname) : old.hostname
            return "\(name) · \(old.ip) · \(old.mac) → \(new.ip) · \(new.mac)"
        }
    }

    private func verbDescription(_ operation: BulkOperation) -> String {
        switch operation {
        case .add: String(localized: "Neue Reservierung anlegen")
        case .update: String(localized: "Vorhandene Reservierung aktualisieren")
        case .delete: String(localized: "Reservierung auf der Firewall löschen")
        }
    }

    private func describe(_ error: ReservationBatchError) -> String {
        switch error {
        case .staleReservation(let name, let ip):
            return String(localized: "Reservierung geändert: ") + "\(name) · \(ip)"
        case .duplicateMAC(let mac):
            return String(localized: "Mehrere Reservierungen nutzen") + " \(mac)"
        case .conflict(let name, let key):
            return "\(name) " + String(localized: "kollidiert mit") + " \(key)"
        }
    }

    private func color(for line: String) -> Color {
        if line.hasPrefix("OK") || line.hasPrefix("Probelauf") { return .secondary }
        if line.hasPrefix(String(localized: "Abgelehnt")) || line.hasPrefix(String(localized: "Unbestätigt"))
            || line.hasPrefix(String(localized: "Vorprüfung gestoppt")) {
            return .red
        }
        if line.hasPrefix(String(localized: "Abgebrochen")) { return .orange }
        return .primary
    }
}
