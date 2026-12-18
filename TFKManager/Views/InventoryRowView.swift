import SwiftUI
import TFKManagerCore

struct InventoryRowView: View {
    let row: InventoryComparisonRow

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if row.entry.name.isEmpty {
                    Text("Ohne Namen")
                        .foregroundStyle(.secondary)
                } else {
                    Text(row.entry.name)
                }
                Text(verbatim: "\(row.entry.ip) · \(row.entry.mac)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(InventoryStatusStyle.label(row.status))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(InventoryStatusStyle.color(row.status).opacity(0.15), in: Capsule())
                .foregroundStyle(InventoryStatusStyle.color(row.status))
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
    }
}

struct InventoryDetailView: View {
    let row: InventoryComparisonRow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Name", value: row.entry.name.isEmpty ? L10n.s("Ohne Namen") : row.entry.name)
                    LabeledContent("IP", value: row.entry.ip)
                    LabeledContent("MAC", value: row.entry.mac)
                    LabeledContent("Status", value: InventoryStatusStyle.label(row.status))
                } footer: {
                    Text(explanation)
                }

                if !row.existing.isEmpty {
                    Section("Vorhandene Reservierung") {
                        ForEach(Array(row.existing.enumerated()), id: \.offset) { _, existing in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(existing.name.isEmpty ? L10n.s("Ohne Namen") : existing.name)
                                Text(verbatim: "\(existing.ip) · \(existing.mac)")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Eintrag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schließen") { dismiss() }
                }
            }
        }
    }

    private var explanation: String {
        switch row.status {
        case .added: L10n.s("Steht im Eingehenden Inventar, ist auf dem TFK Router aber noch nicht vorhanden.")
        case .conflict: L10n.s("Name, IP oder MAC weichen von der vorhandenen Reservierung ab.")
        case .same: L10n.s("Eingehendes Inventar und vorhandene Reservierungen stimmen überein.")
        case .duplicate: L10n.s("Diese Kombination aus Name, IP oder MAC kommt im Eingehenden Inventar mehrfach vor.")
        case .missing: L10n.s("Ist auf dem TFK Router vorhanden, fehlt aber im Eingehenden Inventar.")
        case .incoming: L10n.s("Eintrag aus dem Eingehenden Inventar. Es sind keine vorhandenen Reservierungen geladen.")
        case .existing: L10n.s("Eintrag aus den vorhandenen Reservierungen. Es ist kein Eingehendes Inventar geladen.")
        }
    }
}
