import SwiftUI

struct RootView: View {
    @State private var model = AppModel()

    var body: some View {
        NavigationStack {
            if model.showsLeases {
                LeasesView()
            } else {
                ConnectionView()
            }
        }
        .environment(model)
    }
}

#Preview {
    RootView()
}
