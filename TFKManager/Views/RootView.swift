import SwiftUI

struct RootView: View {
    @State private var model = AppModel()

    var body: some View {
        NavigationStack {
            if model.connection == nil {
                ConnectionView()
            } else {
                LeasesView()
            }
        }
        .environment(model)
    }
}

#Preview {
    RootView()
}
