import SwiftUI
import TFKManagerCore

struct AddressRangesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var drafts: [String: Draft] = [:]
    @State private var loaded = false
    @State private var isSaving = false
    @State private var detectingNetwork: String?
    @State private var errorMessage: String?

    struct Draft: Equatable {
        var start = ""
        var end = ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Die Auslastung vergleicht die Lease-Adressen mit diesen Bereichen (DHCP-Bereich je Netz).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                ForEach(model.availableNetworks, id: \.self) { network in
                    Section {
                        TextField("Erste Adresse", text: binding(network, \.start))
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Letzte Adresse", text: binding(network, \.end))
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if model.isRemoteMode {
                            Button {
                                detect(network)
                            } label: {
                                HStack(spacing: 6) {
                                    if detectingNetwork == network {
                                        ProgressView()
                                            .controlSize(.small)
                                    }
                                    Text("Vom TFK Router erkennen")
                                }
                            }
                            .disabled(detectingNetwork != nil || isSaving)
                        }
                    } header: {
                        Text(network)
                    } footer: {
                        if network == LeaseNetwork.peripherals.rawValue {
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
                    Button("Bereiche speichern") {
                        Task { await save() }
                    }
                    .disabled(isSaving || !loaded || detectingNetwork != nil)
                }
            }
            .task {
                if !loaded { loadDrafts() }
            }
        }
    }

    private func loadDrafts() {
        var loadedDrafts: [String: Draft] = [:]
        for network in model.availableNetworks {
            if model.isRemoteMode {
                let values = model.remoteRangeDraft(for: network)
                loadedDrafts[network] = Draft(start: values.start, end: values.end)
            } else if let range = model.ranges[network] {
                loadedDrafts[network] = Draft(start: range.start.description, end: range.end.description)
            } else {
                loadedDrafts[network] = Draft()
            }
        }
        drafts = loadedDrafts
        loaded = true
    }

    private func binding(_ network: String, _ keyPath: WritableKeyPath<Draft, String>) -> Binding<String> {
        Binding(
            get: { drafts[network, default: Draft()][keyPath: keyPath] },
            set: { drafts[network, default: Draft()][keyPath: keyPath] = $0 }
        )
    }

    private func detect(_ network: String) {
        detectingNetwork = network
        errorMessage = nil
        Task {
            defer { detectingNetwork = nil }
            do {
                let values = try await model.detectRemoteAddressRange(for: network)
                drafts[network, default: Draft()] = Draft(start: values.start, end: values.end)
            } catch {
                errorMessage = AppModel.message(for: error)
            }
        }
    }

    private func save() async {
        guard !isSaving else { return }
        var ranges: [String: AddressRange] = [:]
        for network in model.availableNetworks {
            let draft = drafts[network, default: Draft()]
            if draft.start.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               draft.end.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            guard let range = AddressRange(start: draft.start, end: draft.end) else {
                errorMessage = L10n.s("Der Adressbereich ist ungültig. Erste Adresse, letzte Adresse und Reihenfolge prüfen.")
                    + " (\(network))"
                return
            }
            ranges[network] = range
        }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        if let error = await model.saveRanges(ranges) {
            errorMessage = error
        } else {
            dismiss()
        }
    }
}

#Preview {
    AddressRangesView()
        .environment(AppModel())
}
