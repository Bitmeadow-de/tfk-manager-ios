import SwiftUI

/// Top-level categories mirroring the desktop client's workspace sidebar.
enum AppCategory: String, CaseIterable, Identifiable, Hashable {
    case inventorySync
    case liveLeases
    case firewallLog
    case services
    case systemLog
    case updates
    case networkActivity
    case runHistory
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inventorySync: L10n.s("Inventarabgleich")
        case .liveLeases: L10n.s("Aktuelle Leases")
        case .firewallLog: L10n.s("TFK-Router-Log")
        case .services: L10n.s("Dienste")
        case .systemLog: L10n.s("Systemlog")
        case .updates: L10n.s("Updates")
        case .networkActivity: L10n.s("Netzwerkaktivität")
        case .runHistory: L10n.s("Verlauf")
        case .settings: L10n.s("Einstellungen")
        }
    }

    var systemImage: String {
        switch self {
        case .inventorySync: "list.bullet.rectangle"
        case .liveLeases: "network"
        case .firewallLog: "shield.lefthalf.filled"
        case .services: "server.rack"
        case .systemLog: "doc.text.magnifyingglass"
        case .updates: "arrow.triangle.2.circlepath"
        case .networkActivity: "waveform.path.ecg"
        case .runHistory: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }

    /// Categories reachable through the "Mehr" tab on compact layouts.
    static let moreCategories: [AppCategory] = [
        .systemLog, .updates, .networkActivity, .runHistory, .settings
    ]
}

enum AppTab: Hashable {
    case liveLeases
    case inventorySync
    case firewallLog
    case services
    case more
}

struct CategoryScreen: View {
    let category: AppCategory

    var body: some View {
        switch category {
        case .inventorySync: InventoryView()
        case .liveLeases: LeasesView()
        case .firewallLog: FirewallLogView()
        case .services: ServicesView()
        case .systemLog: LogReaderView()
        case .updates: UpdatesView()
        case .networkActivity: NetworkActivityView()
        case .runHistory: HistoryView()
        case .settings: SettingsView()
        }
    }
}

struct CategorySidebar: View {
    @Binding var selection: AppCategory?

    var body: some View {
        List(selection: $selection) {
            Section {
                ForEach(AppCategory.allCases) { category in
                    Label(category.title, systemImage: category.systemImage)
                        .tag(category)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("TFK Manager")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct MoreView: View {
    var body: some View {
        List {
            Section {
                ForEach(AppCategory.moreCategories) { category in
                    NavigationLink(value: category) {
                        Label(category.title, systemImage: category.systemImage)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Mehr")
    }
}

struct CompactTabRoot: View {
    @Binding var tab: AppTab
    @Binding var morePath: [AppCategory]

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                CategoryScreen(category: .liveLeases)
            }
            .tabItem {
                Label("Aktuelle Leases", systemImage: "network")
            }
            .tag(AppTab.liveLeases)

            NavigationStack {
                CategoryScreen(category: .inventorySync)
            }
            .tabItem {
                Label("Inventarabgleich", systemImage: "list.bullet.rectangle")
            }
            .tag(AppTab.inventorySync)

            NavigationStack {
                CategoryScreen(category: .firewallLog)
            }
            .tabItem {
                Label("TFK-Router-Log", systemImage: "shield.lefthalf.filled")
            }
            .tag(AppTab.firewallLog)

            NavigationStack {
                CategoryScreen(category: .services)
            }
            .tabItem {
                Label("Dienste", systemImage: "server.rack")
            }
            .tag(AppTab.services)

            NavigationStack(path: $morePath) {
                MoreView()
                    .navigationDestination(for: AppCategory.self) { category in
                        CategoryScreen(category: category)
                    }
            }
            .tabItem {
                Label("Mehr", systemImage: "ellipsis")
            }
            .tag(AppTab.more)
        }
    }
}
