import SwiftUI
import TFKManagerCore

struct ConnectionView: View {
    @Environment(AppModel.self) private var model
    @State private var savedPasswordExists = false
    @State private var opnsenseUsername = ""
    @State private var opnsensePassword = ""

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Verbindung", selection: Binding(
                    get: { model.connectionMode },
                    set: { newMode in
                        model.setConnectionMode(newMode)
                    }
                )) {
                    Text("Direkt zum TFK Router").tag(ConnectionMode.direct)
                    Text("IServ (Remote)").tag(ConnectionMode.remote)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Verbindung")
            } footer: {
                Text("Direkt mit einem TFK Router oder aus der Ferne über IServ verbinden.")
            }

            if model.connectionMode == .remote {
                RemoteConnectionSections(
                    opnsenseUsername: $opnsenseUsername,
                    opnsensePassword: $opnsensePassword
                )
            } else {
                DirectConnectionSections(savedPasswordExists: $savedPasswordExists)
            }

            Section {
                Button {
                    model.enterDemoMode()
                } label: {
                    Label("Demo-Modus starten", systemImage: "play.circle")
                }
            } header: {
                Text("Ohne TFK Router testen")
            } footer: {
                Text("Öffnet die App mit lokalen Beispieldaten. Es wird keine Verbindung zu einem TFK Router hergestellt und nichts geschrieben.")
            }
        }
        .navigationTitle(model.connectionMode == .remote ? L10n.s("IServ (Remote)") : L10n.s("Anmelden"))
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            savedPasswordExists = model.hasSavedPassword()
            syncOpnsenseUsername()
        }
        .onChange(of: model.address) { _, _ in savedPasswordExists = model.hasSavedPassword() }
        .onChange(of: model.username) { _, _ in savedPasswordExists = model.hasSavedPassword() }
        .onChange(of: model.remoteState) { _, _ in syncOpnsenseUsername() }
        .sheet(item: $model.pendingCertificate) { pending in
            CertificateTrustView(pending: pending) {
                Task { await model.trustPendingCertificate() }
            } cancel: {
                model.cancelPendingCertificate()
            }
        }
    }

    private func syncOpnsenseUsername() {
        if case .opnsenseLoginRequired(let username) = model.remoteState {
            opnsenseUsername = username ?? ""
        }
    }

}

private struct DirectConnectionSections: View {
    @Environment(AppModel.self) private var model
    @Binding var savedPasswordExists: Bool

    var body: some View {
        @Bindable var model = model
        Section {
            TextField("TFK-Router-URL", text: $model.address, prompt: Text(verbatim: "https://tfk-router.schule.de"))
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Benutzername", text: $model.username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Passwort", text: $model.password)
                .textContentType(.password)
        } header: {
            Text("TFK Router")
        } footer: {
            Text("Port 81 wird ergänzt, wenn keiner angegeben ist. Selbstsignierte Zertifikate werden nach Prüfung des Fingerabdrucks vertraut.")
        }

        Section {
            Toggle("Passwort speichern", isOn: Binding(
                get: { model.remembersPassword },
                set: { newValue in
                    model.remembersPassword = newValue
                    if !newValue {
                        model.forgetSavedPassword()
                    }
                    savedPasswordExists = model.hasSavedPassword()
                }
            ))
            if savedPasswordExists {
                Label {
                    Text(verbatim: "\(L10n.s("Passwort gespeichert")) · \(model.username)")
                } icon: {
                    Image(systemName: "key.fill")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                Button("Gespeichertes Passwort löschen", role: .destructive) {
                    model.forgetSavedPassword()
                    savedPasswordExists = model.hasSavedPassword()
                }
                .font(.footnote)
            }
        } footer: {
            Text("Das Passwort wird im Schlüsselbund gespeichert und mit Face ID, Touch ID oder dem Gerätecode entsperrt.")
        }

        Section {
            Button {
                Task { await model.connect() }
            } label: {
                HStack(spacing: 8) {
                    Spacer()
                    if model.isConnecting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(model.isConnecting ? L10n.s("Anmeldung läuft…") : L10n.s("Anmelden"))
                    Spacer()
                }
            }
            .disabled(!model.canSubmit)
        }

        if let message = model.errorMessage {
            Section {
                Label {
                    Text(message)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(.red)
            }
        }
    }
}

private struct RemoteConnectionSections: View {
    @Environment(AppModel.self) private var model
    @Binding var opnsenseUsername: String
    @Binding var opnsensePassword: String

    private var isBusy: Bool {
        switch model.remoteState {
        case .pairing, .bootstrapping: true
        default: false
        }
    }

    private var addressEntered: Bool {
        !model.remoteProfile.iservAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            statusSection
            addressSection
            switch model.remoteState {
            case .unpaired:
                pairingSection
            case .pairing:
                pairingProgressSection
            case .bootstrapping:
                bootstrapSection
            case .remoteDisabled:
                disabledSection
            case .accessDenied:
                accessDeniedSection
            case .networkError(let message):
                networkErrorSection(message)
            case .opnsenseLoginRequired:
                opnsenseLoginSection
            case .ready:
                EmptyView()
            }
            if let info = model.remoteInfoMessage, !info.isEmpty,
               !isBusy,
               case .unpaired = model.remoteState {
                Section {
                    Label(info, systemImage: "info.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let message = model.remoteMessage, !message.isEmpty,
               !isBusy,
               case .networkError = model.remoteState {
                EmptyView()
            } else if let message = model.remoteMessage, !message.isEmpty,
                      !isBusy,
                      !isDisabledOrDenied {
                Section {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var isDisabledOrDenied: Bool {
        switch model.remoteState {
        case .remoteDisabled, .accessDenied: true
        default: false
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        Section {
            HStack(spacing: 10) {
                switch model.remoteState {
                case .pairing, .bootstrapping:
                    ProgressView()
                        .controlSize(.small)
                case .ready:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .networkError, .accessDenied, .remoteDisabled:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                default:
                    Image(systemName: "network")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.subheadline.weight(.medium))
                    if let detail = statusDetail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var statusTitle: String {
        switch model.remoteState {
        case .unpaired: L10n.s("Nicht gekoppelt")
        case .pairing: L10n.s("Kopplung läuft…")
        case .remoteDisabled: L10n.s("Remote-Zugriff deaktiviert")
        case .accessDenied: L10n.s("Zugriff verweigert")
        case .bootstrapping: model.remoteStatusDetail ?? L10n.s("Verbindung zu IServ wird hergestellt…")
        case .opnsenseLoginRequired: L10n.s("OPNsense-Anmeldung erforderlich")
        case .ready: L10n.s("Bereit")
        case .networkError: L10n.s("Netzwerkfehler")
        }
    }

    private var statusDetail: String? {
        switch model.remoteState {
        case .unpaired:
            L10n.s("Dieses Gerät mit IServ koppeln, um TFK Manager aus der Ferne zu nutzen.")
        case .bootstrapping:
            model.remoteStatusDetail == nil ? L10n.s("IServ-Sitzung wird geprüft…") : nil
        case .networkError(let message):
            message
        case .remoteDisabled:
            model.remoteMessage
        case .accessDenied:
            model.remoteMessage
        default:
            nil
        }
    }

    private var addressSection: some View {
        Section {
            TextField(
                "IServ-Adresse",
                text: Binding(
                    get: { model.remoteProfile.iservAddress },
                    set: { newValue in
                        model.remoteProfile.iservAddress = newValue
                        model.saveRemoteProfile()
                    }
                ),
                prompt: Text(verbatim: "https://iserv.schule.de")
            )
            .textContentType(.URL)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(isBusy)

            Button {
                Task {
                    let entered = model.remoteProfile.iservAddress
                    await model.activateRemote(addressOverride: entered, updateField: true)
                }
            } label: {
                HStack(spacing: 8) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isBusy && isProbing ? L10n.s("IServ-Paket wird geprüft…") : L10n.s("IServ-Verbindung prüfen"))
                }
            }
            .disabled(isBusy || !addressEntered)
        } header: {
            Text("IServ-Verbindung")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("TFK Manager über eine IServ-Instanz bedienen. Die App benötigt keinen direkten Zugriff auf den TFK Router.")
                Text("IServ-Adresse mit oder ohne Paketpfad /tfk-manager eingeben. Ohne Paketpfad wird /tfk-manager ergänzt.")
                Text("Die Anmeldung erfolgt über IServ; OPNsense-Zugangsdaten werden nur an IServ gesendet.")
            }
        }
    }

    private var isProbing: Bool {
        if case .bootstrapping = model.remoteState {
            return model.remoteSession == nil
        }
        return false
    }

    private var pairingSection: some View {
        Section {
            Text("Zum Koppeln wird IServ in einer sicheren Browser-Sitzung geöffnet. Nach der Bestätigung kann dieses Gerät TFK Manager mit Ihrem OPNsense-Zugang aus der Ferne nutzen.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            TextField(
                "Gerätename",
                text: Binding(
                    get: { model.remoteProfile.deviceName },
                    set: { newValue in
                        model.remoteProfile.deviceName = newValue
                        model.saveRemoteProfile()
                    }
                )
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Button {
                Task { await model.pairRemoteDevice() }
            } label: {
                HStack(spacing: 8) {
                    Spacer()
                    if case .pairing = model.remoteState { ProgressView().controlSize(.small) }
                    Text(model.remoteProfile.iservUser.isEmpty && model.remoteProfile.deviceID.isEmpty
                        ? L10n.s("Koppeln")
                        : L10n.s("Erneut koppeln"))
                    Spacer()
                }
            }
            .disabled(isBusy || !addressEntered)
        } header: {
            Text("Gerät koppeln")
        } footer: {
            Text("Nach dem Koppeln kann die App mit Ihrem OPNsense-Zugang Leases lesen und ändern, solange sie unter „Geräte“ nicht widerrufen wird.")
        }
    }

    private var pairingProgressSection: some View {
        Section {
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kopplung läuft…")
                        .font(.subheadline)
                    Text("IServ-Anmeldung wird geöffnet…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Die Kopplungsseite wird im Browser geöffnet. Dort mit IServ anmelden und „Koppeln“ wählen.")
        }
    }

    private var bootstrapSection: some View {
        Section {
            HStack(spacing: 10) {
                ProgressView()
                Text(model.remoteStatusDetail ?? L10n.s("Verbindung zu IServ wird hergestellt…"))
                    .font(.subheadline)
            }
        }
    }

    private var disabledSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Remote-Zugriff deaktiviert")
                        .fontWeight(.semibold)
                    Text("Remote-Zugriff ist auf diesem IServ nicht aktiviert.")
                    Text("Ein Administrator muss TfkmanagerRemoteEnabled unter Verwaltung > Einstellungen > Modul: TFK Manager aktivieren und iservchk ausführen.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(.orange)
        }
    }

    private var accessDeniedSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Zugriff verweigert")
                        .fontWeight(.semibold)
                    Text("Kein Zugriff auf TFK Manager. Das IServ-Konto ist nicht in einer zulässigen Gruppe oder Rolle.")
                        .font(.footnote)
                }
            } icon: {
                Image(systemName: "lock.trianglebadge.exclamationmark.fill")
            }
            .foregroundStyle(.red)
            Button("Erneut versuchen") {
                Task { await model.retryRemoteActivation() }
            }
        }
    }

    private func networkErrorSection(_ message: String) -> some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Netzwerkfehler")
                        .fontWeight(.semibold)
                    Text(message)
                        .font(.footnote)
                }
            } icon: {
                Image(systemName: "wifi.exclamationmark")
            }
            .foregroundStyle(.red)
            Button("Erneut versuchen") {
                Task { await model.retryRemoteActivation() }
            }
        }
    }

    @ViewBuilder
    private var opnsenseLoginSection: some View {
        let saved = model.remoteOpnsenseStatus?.saved ?? model.remoteSession?.opnsense?.saved ?? false
        Section {
            if let url = model.remoteSession?.config?.opnsenseURL, !url.isEmpty {
                LabeledContent("TFK-Router-URL", value: url)
            }
            Text("Mit dem Konto anmelden, das für die OPNsense-Weboberfläche verwendet wird.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            TextField("Benutzername", text: $opnsenseUsername)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(model.remoteOpnsenseConnecting)
            SecureField("Passwort", text: $opnsensePassword)
                .textContentType(.password)
                .disabled(model.remoteOpnsenseConnecting)
        } header: {
            Text("OPNsense-Anmeldung")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Die Zugangsdaten werden verschlüsselt für dieses IServ-Konto gespeichert und für die automatische Anmeldung an der OPNsense verwendet.")
                Text("Das Passwort wird nur an IServ gesendet und nicht auf diesem Gerät gespeichert.")
            }
        }

        if let error = model.remoteOpnsenseError, !error.isEmpty {
            Section {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        if let info = model.remoteOpnsenseInfo, !info.isEmpty {
            Section {
                Label(info, systemImage: "info.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            Button {
                let username = opnsenseUsername
                let password = opnsensePassword
                opnsensePassword = ""
                Task { await model.loginOpnsense(username: username, password: password) }
            } label: {
                HStack(spacing: 8) {
                    Spacer()
                    if model.remoteOpnsenseConnecting {
                        ProgressView()
                            .controlSize(.small)
                        Text("Verbinde mit OPNsense…")
                    } else {
                        Text("Anmelden")
                    }
                    Spacer()
                }
            }
            .disabled(model.remoteOpnsenseConnecting)

            if saved {
                Button {
                    Task { await model.connectSavedOpnsense() }
                } label: {
                    Label("Mit gespeicherten Zugangsdaten verbinden", systemImage: "key.fill")
                }
                .disabled(model.remoteOpnsenseConnecting)
            }
            if model.remoteOpnsenseRetryAvailable {
                Button {
                    Task { await model.retryOpnsenseConnect() }
                } label: {
                    Label("Erneut versuchen", systemImage: "arrow.clockwise")
                }
                .disabled(model.remoteOpnsenseConnecting)
            }
        } footer: {
            Text("Gespeicherte Zugangsdaten gelten für dieses IServ-Konto auch in der Weboberfläche und auf anderen gekoppelten Geräten.")
        }
    }
}

#Preview {
    NavigationStack {
        ConnectionView()
    }
    .environment(AppModel())
}
