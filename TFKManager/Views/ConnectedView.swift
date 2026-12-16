import SwiftUI

struct ConnectedView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if let connection = model.connection {
                Section {
                    LabeledContent("Adresse", value: connection.origin.absoluteString)
                    LabeledContent("Benutzername", value: connection.username)
                } header: {
                    Text("Verbindung")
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
                    ContentUnavailableView {
                        Label("Verbunden", systemImage: "checkmark.circle")
                    } description: {
                        Text("Die Lease-Übersicht folgt im nächsten Schritt.")
                    }
                }
                .listRowBackground(Color.clear)

                Section {
                    Button("Abmelden", role: .destructive) {
                        model.signOut()
                    }
                }
            }
        }
        .navigationTitle("Verbunden")
    }
}

#Preview {
    NavigationStack {
        ConnectedView()
    }
    .environment(AppModel())
}
