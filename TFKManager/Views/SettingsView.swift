import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var apiUser = ""
    @State private var apiKey = ""
    @State private var apiSecret = ""
    @State private var message: String?
    @State private var isWorking = false

    private var directAPI: ApplianceAPI? {
        model.connection?.api as? ApplianceAPI
    }

    var body: some View {
        Form {
            if model.isDemo {
                Section("Demo-Modus") {
                    Text("Lokale Beispieldaten – keine Verbindung zur Firewall.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Demo beenden", role: .destructive) {
                        model.signOut()
                    }
                }
            } else if let connection = model.connection {
                Section("Verbindung") {
                    LabeledContent("Firewall", value: connection.origin.absoluteString)
                    LabeledContent("Benutzername", value: connection.username)
                    Button("Abmelden", role: .destructive) {
                        model.signOut()
                    }
                }
            }

            Section {
                Picker("Sprache", selection: Binding(
                    get: { model.language },
                    set: { model.language = $0 }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
            } header: {
                Text("Sprache")
            } footer: {
                Text("Die Sprache wird sofort für die gesamte App übernommen. „Systemsprache“ folgt der iOS-Einstellung.")
            }

            Section {
                Toggle("Leases automatisch aktualisieren", isOn: Binding(
                    get: { model.autoRefreshLeases },
                    set: { model.autoRefreshLeases = $0 }
                ))
            } header: {
                Text("Aktualisierung")
            } footer: {
                Text("Erfolgreiche Aktualisierungen laufen etwa alle zwei Minuten, bei Fehlern mit wachsendem Abstand bis zu drei Minuten. Während Änderungen geprüft oder geschrieben werden, pausiert die automatische Aktualisierung.")
            }

            if directAPI != nil, let origin = model.connection?.origin {
                apiAccountSection(origin: origin)
            }

            if let message {
                Section {
                    Label(message, systemImage: "info.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Einstellungen")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - OPNsense API account

    @ViewBuilder
    private func apiAccountSection(origin: URL) -> some View {
        Section {
            TextField("API-Benutzername", text: $apiUser)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API-Schlüssel", text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API-Geheimnis", text: $apiSecret)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if CredentialStore.hasStoredAPIAccount(origin: origin) {
                Label("Ein API-Account ist für diese Firewall gespeichert.", systemImage: "checkmark.seal")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Button {
                loadSaved(origin: origin)
            } label: {
                Label("Gespeicherten Account laden", systemImage: "key")
            }
            .disabled(isWorking || !CredentialStore.hasStoredAPIAccount(origin: origin))

            Button {
                Task { await discover(origin: origin) }
            } label: {
                Label("Account auf der Firewall entdecken", systemImage: "sparkle.magnifyingglass")
            }
            .disabled(isWorking)

            Button {
                save(origin: origin)
            } label: {
                Label("API-Account speichern", systemImage: "square.and.arrow.down")
            }
            .disabled(isWorking || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || apiSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if CredentialStore.hasStoredAPIAccount(origin: origin) {
                Button(role: .destructive) {
                    removeSaved(origin: origin)
                } label: {
                    Label("Gespeicherten API-Account entfernen", systemImage: "trash")
                }
                .disabled(isWorking)
            }
        } header: {
            Text("OPNsense API-Zugang")
        } footer: {
            Text("Mit API-Schlüssel und -Geheimnis weicht der Reservierungsabgleich auf den API-Zugang der Firewall aus, wenn die GUI-Sitzung keine verwertbaren Daten liefert. Der Zugang wird im Schlüsselbund gespeichert und mit Face ID, Touch ID oder Gerätecode geschützt. Beim Anmelden wird ein fehlender Zugang automatisch über die Firewall ermittelt.")
        }
    }

    private func loadSaved(origin: URL) {
        do {
            guard let account = try CredentialStore.apiAccount(
                origin: origin,
                prompt: L10n.s("API-Zugang entsperren.")
            ) else {
                message = L10n.s("Kein API-Account gespeichert.")
                return
            }
            apiUser = account.username
            apiKey = account.key
            apiSecret = account.secret
            message = L10n.s("Gespeicherter API-Account geladen.")
        } catch is CancellationError {
            message = L10n.s("Abgebrochen.")
        } catch {
            message = AppModel.message(for: error)
        }
    }

    private func discover(origin: URL) async {
        guard let api = directAPI else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let account = try await api.discoverAPIAccount()
            apiUser = account.username
            apiKey = account.key
            apiSecret = account.secret
            try CredentialStore.storeAPIAccount(account, origin: origin)
            message = L10n.s("API-Account von der Firewall geladen und gespeichert.")
        } catch is CancellationError {
            message = L10n.s("Abgebrochen.")
        } catch ApplianceAPIError.invalidResponse {
            message = L10n.s("Die Firewall hat keine API-Zugangsdaten geliefert.")
        } catch {
            message = AppModel.message(for: error)
        }
    }

    private func save(origin: URL) {
        let account = APIAccount(
            username: apiUser.trimmingCharacters(in: .whitespacesAndNewlines),
            key: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            secret: apiSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard account.isUsable else {
            message = L10n.s("API-Schlüssel und API-Geheimnis dürfen nicht leer sein.")
            return
        }
        do {
            try CredentialStore.storeAPIAccount(account, origin: origin)
            apiUser = account.username
            apiKey = account.key
            apiSecret = account.secret
            message = L10n.s("API-Account gespeichert.")
        } catch {
            message = AppModel.message(for: error)
        }
    }

    private func removeSaved(origin: URL) {
        do {
            try CredentialStore.removeAPIAccount(origin: origin)
            apiUser = ""
            apiKey = ""
            apiSecret = ""
            message = L10n.s("API-Account entfernt.")
        } catch {
            message = AppModel.message(for: error)
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
    .environment(AppModel())
}
