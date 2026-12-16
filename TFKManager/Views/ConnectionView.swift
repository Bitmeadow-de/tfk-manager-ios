import SwiftUI

struct ConnectionView: View {
    @Environment(AppModel.self) private var model
    @State private var savedPasswordExists = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                TextField("Adresse", text: $model.address, prompt: Text("https://firewall.schule.de"))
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
                Text("Firewall")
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
                        Text(verbatim: "\(String(localized: "Passwort gespeichert")) · \(model.username)")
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
                        Text(model.isConnecting ? String(localized: "Anmeldung läuft…") : String(localized: "Anmelden"))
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

            Section {
                Button {
                    model.enterDemoMode()
                } label: {
                    Label("Demo-Modus starten", systemImage: "play.circle")
                }
            } header: {
                Text("Ohne Firewall testen")
            } footer: {
                Text("Öffnet die App mit lokalen Beispieldaten. Es wird keine Verbindung zu einer Firewall hergestellt und nichts geschrieben.")
            }
        }
        .navigationTitle("Anmelden")
        .scrollDismissesKeyboard(.interactively)
        .onAppear { savedPasswordExists = model.hasSavedPassword() }
        .onChange(of: model.address) { _, _ in savedPasswordExists = model.hasSavedPassword() }
        .onChange(of: model.username) { _, _ in savedPasswordExists = model.hasSavedPassword() }
        .sheet(item: $model.pendingCertificate) { pending in
            CertificateTrustView(pending: pending) {
                Task { await model.trustPendingCertificate() }
            } cancel: {
                model.cancelPendingCertificate()
            }
        }
    }
}

#Preview {
    NavigationStack {
        ConnectionView()
    }
    .environment(AppModel())
}
