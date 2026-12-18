import SwiftUI

struct CertificateTrustView: View {
    let pending: AppModel.PendingCertificate
    let trust: () -> Void
    let cancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(pending.origin.absoluteString)
                        .textSelection(.enabled)
                } header: {
                    Text("TFK Router")
                }

                Section {
                    Text(pending.fingerprint)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                } header: {
                    Text("SHA-256-Fingerabdruck")
                } footer: {
                    Text("Vergleiche den Fingerabdruck mit dem Eintrag in OPNsense unter System → Vertrauen → Zertifikate.")
                }

                Section {
                    Text("Der TFK Router verwendet ein selbstsigniertes Zertifikat. Nur vertrauen, wenn die Adresse zu Ihrer Schule gehört.")
                }

                Section {
                    Button {
                        trust()
                    } label: {
                        Text("Vertrauen und anmelden")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle("Zertifikat prüfen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") {
                        cancel()
                    }
                }
            }
        }
    }
}

#Preview {
    CertificateTrustView(
        pending: AppModel.PendingCertificate(
            origin: URL(string: "https://firewall.schule.de:81")!,
            fingerprint: "4f2a8c1e9b7d3a5c6e8f0a2b4c6d8e0f1a3b5c7d9e1f3a5b7c9d1e3f5a7b9c1d"
        ),
        trust: {},
        cancel: {}
    )
}
