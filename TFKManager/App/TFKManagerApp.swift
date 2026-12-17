import SwiftUI

@main
struct TFKManagerApp: App {
    init() {
        LanguageBundle.apply(LanguageStore.stored)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
