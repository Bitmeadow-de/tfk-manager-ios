import SwiftUI

struct RootView: View {
    @State private var model = AppModel()
    @State private var selection = 0

    var body: some View {
        Group {
            if model.showsLeases {
                TabView(selection: $selection) {
                    NavigationStack {
                        LeasesView()
                    }
                    .tabItem {
                        Label("Leases", systemImage: "network")
                    }
                    .tag(0)

                    NavigationStack {
                        InventoryView()
                    }
                    .tabItem {
                        Label("Inventar", systemImage: "list.bullet.rectangle")
                    }
                    .tag(1)

                    NavigationStack {
                        SystemView()
                    }
                    .tabItem {
                        Label("System", systemImage: "server.rack")
                    }
                    .tag(2)
                }
            } else {
                NavigationStack {
                    ConnectionView()
                }
            }
        }
        .environment(model)
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-demoInventory") {
                selection = 1
            } else if ProcessInfo.processInfo.arguments.contains("-demoSystem") {
                selection = 2
            }
            #endif
        }
    }
}

#Preview {
    RootView()
}
