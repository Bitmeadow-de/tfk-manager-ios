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
                    LabeledContent("Name", value: row.entry.name.isEmpty ? String(localized: "Ohne Namen") : row.entry.name)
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
                                Text(existing.name.isEmpty ? String(localized: "Ohne Namen") : existing.name)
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
        case .added: String(localized: "Steht in der Soll-Liste, ist auf der Firewall aber noch nicht vorhanden.")
        case .conflict: String(localized: "Name, IP oder MAC weichen von der vorhandenen Reservierung ab.")
        case .same: String(localized: "Soll und Bestand stimmen überein.")
        case .duplicate: String(localized: "Diese Kombination aus Name, IP oder MAC kommt in der Soll-Liste mehrfach vor.")
        case .missing: String(localized: "Ist auf der Firewall vorhanden, fehlt aber in der Soll-Liste.")
        case .incoming: String(localized: "Eintrag aus der Soll-Liste. Es ist kein Bestand geladen.")
        case .existing: String(localized: "Eintrag aus dem Bestand. Es ist keine Soll-Liste geladen.")
        }
    }
}
