import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var apiUser = ""
    @State private var apiKey = ""
    @State private var apiSecret = ""
    @State private var message: String?
    @State private var isWorking = false
    @State private var confirmsForget = false
    @State private var confirmsUnpair = false

    private var directAPI: ApplianceAPI? {
        model.connection?.api as? ApplianceAPI
    }

    var body: some View {
        Form {
            if model.isDemo {
                Section("Demo-Modus") {
                    Text("Lokale Beispieldaten – keine Verbindung zum TFK Router.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Demo beenden", role: .destructive) {
                        model.signOut()
                    }
                }
            } else if model.isRemoteMode {
                remoteSections
            } else if let connection = model.connection {
                Section("Verbindung") {
                    LabeledContent("TFK Router", value: connection.origin.absoluteString)
                    LabeledContent("Benutzername", value: connection.username)
                    Button("Trennen", role: .destructive) {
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
                Text("Lease-Aktualisierung")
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
        .confirmationDialog(
            L10n.s("Zugangsdaten löschen"),
            isPresented: $confirmsForget,
            titleVisibility: .visible
        ) {
            Button("Gespeicherte Zugangsdaten löschen", role: .destructive) {
                Task { await model.forgetOpnsenseCredentials() }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Gespeicherte OPNsense-Zugangsdaten für dieses IServ-Konto wirklich löschen? Die automatische Anmeldung ist danach nicht mehr möglich, und andere gekoppelte Geräte werden abgemeldet.")
        }
        .confirmationDialog(
            L10nF("Gerät „{}“ wirklich widerrufen? Die App muss danach neu gekoppelt werden.", deviceName),
            isPresented: $confirmsUnpair,
            titleVisibility: .visible
        ) {
            Button("Gerät widerrufen", role: .destructive) {
                Task { await model.unpairRemoteDevice() }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Beim Entkoppeln wird der Zugang dieses Geräts auf dem IServ widerrufen und die Tokens werden aus dem Schlüsselbund gelöscht.")
        }
    }

    private var deviceName: String {
        let trimmed = model.remoteProfile.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.s("Gerät") : trimmed
    }

    // MARK: - Remote mode

    @ViewBuilder
    private var remoteSections: some View {
        Section {
            LabeledContent("IServ-Instanz", value: model.remoteProfile.instance.isEmpty ? "–" : model.remoteProfile.instance)
            LabeledContent("IServ-Benutzer", value: model.remoteProfile.iservUser.isEmpty ? "–" : model.remoteProfile.iservUser)
            if let status = model.remoteOpnsenseStatus, status.connected {
                LabeledContent("OPNsense-Anmeldung", value: status.username.map { L10nF("Über IServ verbunden als {}", $0) } ?? L10n.s("Bereit"))
            }
        } header: {
            Text("IServ-Verbindung")
        } footer: {
            Text("Die App verbindet sich über HTTPS mit dieser IServ-Instanz. Tokens liegen nur im Schlüsselbund dieses Geräts.")
        }

        Section {
            LabeledContent("Gerätename", value: model.remoteProfile.deviceName.isEmpty ? deviceName : model.remoteProfile.deviceName)
            LabeledContent("Geräte-ID", value: model.remoteProfile.deviceID.isEmpty ? "–" : model.remoteProfile.deviceID)
            LabeledContent("IServ-Benutzer", value: model.remoteProfile.iservUser.isEmpty ? "–" : model.remoteProfile.iservUser)
        } header: {
            Text("Gekoppeltes Gerät")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Gekoppelte Geräte können auch in der IServ-Weboberfläche unter „Geräte“ widerrufen werden.")
                Text("Die Geräteliste ist nur in der IServ-Weboberfläche verfügbar.")
                Text("Beim Entkoppeln wird der Zugang dieses Geräts auf dem IServ widerrufen und die Tokens werden aus dem Schlüsselbund gelöscht.")
            }
        }

        Section {
            Button("Gespeicherte Zugangsdaten löschen", role: .destructive) {
                confirmsForget = true
            }
            .disabled(model.remoteOpnsenseConnecting)
        } header: {
            Text("OPNsense-Anmeldung")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Trennen beendet nur die OPNsense-Sitzung dieses Geräts; die gespeicherten Zugangsdaten bleiben erhalten.")
                Text("Gespeicherte Zugangsdaten gelten für dieses IServ-Konto auch in der Weboberfläche und auf anderen gekoppelten Geräten.")
            }
        }

        Section {
            Button("Trennen", role: .destructive) {
                Task { await model.disconnectOpnsense() }
            }
            .disabled(model.remoteOpnsenseConnecting)
            Button("Gerät widerrufen", role: .destructive) {
                confirmsUnpair = true
            }
            .disabled(model.remoteSettingsWorking)
        } header: {
            Text("Geräte")
        } footer: {
            Text("Gekoppelte Geräte können auch in der IServ-Weboberfläche unter „Geräte“ widerrufen werden.")
        }

        if let message = model.remoteSettingsMessage, !message.isEmpty {
            Section {
                Label(message, systemImage: "info.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - OPNsense API account (direct mode)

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
                Label("Ein API-Konto ist für diesen TFK Router gespeichert.", systemImage: "checkmark.seal")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Button {
                loadSaved(origin: origin)
            } label: {
                Label("Gespeichertes Konto laden", systemImage: "key")
            }
            .disabled(isWorking || !CredentialStore.hasStoredAPIAccount(origin: origin))

            Button {
                Task { await discover(origin: origin) }
            } label: {
                Label("API-Konto ermitteln", systemImage: "sparkle.magnifyingglass")
            }
            .disabled(isWorking)

            Button {
                save(origin: origin)
            } label: {
                Label("API-Konto speichern", systemImage: "square.and.arrow.down")
            }
            .disabled(isWorking || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || apiSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if CredentialStore.hasStoredAPIAccount(origin: origin) {
                Button(role: .destructive) {
                    removeSaved(origin: origin)
                } label: {
                    Label("Gespeichertes API-Konto entfernen", systemImage: "trash")
                }
                .disabled(isWorking)
            }
        } header: {
            Text("OPNsense-API-Konto")
        } footer: {
            Text("Mit API-Schlüssel und -Geheimnis weicht der Reservierungsabgleich auf den API-Zugang des TFK Routers aus, wenn die GUI-Sitzung keine verwertbaren Daten liefert. Der Zugang wird im Schlüsselbund gespeichert und mit Face ID, Touch ID oder Gerätecode geschützt. Beim Anmelden wird ein fehlender Zugang automatisch über den TFK Router ermittelt.")
        }
    }

    private func loadSaved(origin: URL) {
        do {
            guard let account = try CredentialStore.apiAccount(
                origin: origin,
                prompt: L10n.s("API-Zugang entsperren.")
            ) else {
                message = L10n.s("Kein gespeichertes API-Konto.")
                return
            }
            apiUser = account.username
            apiKey = account.key
            apiSecret = account.secret
            message = L10n.s("Gespeichertes Konto geladen.")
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
            message = L10n.s("API-Konto geladen und gespeichert.")
        } catch is CancellationError {
            message = L10n.s("Abgebrochen.")
        } catch ApplianceAPIError.invalidResponse {
            message = L10n.s("Der TFK Router hat keine API-Zugangsdaten geliefert.")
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
            message = L10n.s("API-Konto gespeichert.")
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
            message = L10n.s("API-Konto entfernt.")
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
