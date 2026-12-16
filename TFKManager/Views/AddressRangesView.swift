import SwiftUI
import TFKManagerCore

struct AddressRangesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var drafts: [LeaseNetwork: Draft]
    @State private var errorMessage: String?

    struct Draft: Equatable {
        var start = ""
        var end = ""
    }

    init(ranges: [LeaseNetwork: AddressRange]) {
        var drafts: [LeaseNetwork: Draft] = [:]
        for network in LeaseNetwork.allCases {
            let range = ranges[network]
            drafts[network] = Draft(start: range?.start.description ?? "", end: range?.end.description ?? "")
        }
        _drafts = State(initialValue: drafts)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Die Auslastung vergleicht die Lease-Adressen mit diesen Bereichen (DHCP-Bereich je Netz).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                ForEach(LeaseNetwork.allCases) { network in
                    Section {
                        TextField("Erste Adresse", text: binding(network, \.start))
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Letzte Adresse", text: binding(network, \.end))
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text(network.rawValue)
                    } footer: {
                        if network == .peripherals {
                            Text("Optional. Ohne Bereich wird für dieses Netz keine Auslastung berechnet.")
                        } else {
                            Text("Zum Beispiel 10.0.0.100 bis 10.0.0.199.")
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Adressbereiche")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        save()
                    }
                }
            }
        }
    }

    private func binding(_ network: LeaseNetwork, _ keyPath: WritableKeyPath<Draft, String>) -> Binding<String> {
        Binding(
            get: { drafts[network, default: Draft()][keyPath: keyPath] },
            set: { drafts[network, default: Draft()][keyPath: keyPath] = $0 }
        )
    }

    private func save() {
        var ranges: [LeaseNetwork: AddressRange] = [:]
        for network in LeaseNetwork.allCases {
            let draft = drafts[network, default: Draft()]
            if draft.start.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               draft.end.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            guard let range = AddressRange(start: draft.start, end: draft.end) else {
                errorMessage = String(localized: "Der Adressbereich ist ungültig. Erste Adresse, letzte Adresse und Reihenfolge prüfen.")
                    + " (\(network.rawValue))"
                return
            }
            ranges[network] = range
        }
        model.saveRanges(ranges)
        dismiss()
    }
}

#Preview {
    AddressRangesView(ranges: [:])
        .environment(AppModel())
}
