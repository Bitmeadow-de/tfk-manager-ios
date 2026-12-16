import SwiftUI

struct RootView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("TFK Manager", systemImage: "network")
            } description: {
                Text("Verbindung und Leases folgen im nächsten Schritt.")
            }
            .navigationTitle("TFK Manager")
        }
    }
}

#Preview {
    RootView()
}
