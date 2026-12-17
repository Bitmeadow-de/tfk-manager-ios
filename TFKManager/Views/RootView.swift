import SwiftUI

struct RootView: View {
    @State private var model = AppModel()
    @State private var tab: AppTab = .liveLeases
    @State private var morePath: [AppCategory] = []
    @State private var sidebarSelection: AppCategory? = .liveLeases
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            if model.showsLeases {
                if horizontalSizeClass == .regular {
                    NavigationSplitView {
                        CategorySidebar(selection: $sidebarSelection)
                    } detail: {
                        NavigationStack {
                            CategoryScreen(category: sidebarSelection ?? .liveLeases)
                        }
                        .id(sidebarSelection)
                    }
                    .navigationSplitViewStyle(.balanced)
                } else {
                    CompactTabRoot(tab: $tab, morePath: $morePath)
                }
            } else {
                NavigationStack {
                    ConnectionView()
                }
            }
        }
        .environment(model)
        .environment(\.locale, model.language.locale)
        .id(model.language)
        .task { applyDebugCategory() }
    }

    private func applyDebugCategory() {
        #if DEBUG
        guard model.isDemo else { return }
        let args = ProcessInfo.processInfo.arguments
        var category: AppCategory?
        if args.contains("-demoInventory") {
            category = .inventorySync
        } else if args.contains("-demoFirewall") {
            category = .firewallLog
        } else if args.contains("-demoActivity") {
            category = .networkActivity
        } else if args.contains("-demoLog") {
            category = .systemLog
        } else if args.contains("-demoSettings") {
            category = .settings
        } else if args.contains("-demoSystem") {
            category = .services
        } else if args.contains("-demoUpdates") {
            category = .updates
        }
        guard let category else { return }
        sidebarSelection = category
        switch category {
        case .liveLeases:
            tab = .liveLeases
        case .inventorySync:
            tab = .inventorySync
        case .firewallLog:
            tab = .firewallLog
        case .services:
            tab = .services
        case .systemLog, .updates, .networkActivity, .runHistory, .settings:
            tab = .more
            morePath = [category]
        }
        #endif
    }
}

#Preview {
    RootView()
}
