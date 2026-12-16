import SwiftUI

struct ConnectionView: View {
    @Environment(AppModel.self) private var model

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
                Toggle("Passwort auf diesem Gerät speichern", isOn: $model.remembersPassword)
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
        }
        .navigationTitle("Anmelden")
        .scrollDismissesKeyboard(.interactively)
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
