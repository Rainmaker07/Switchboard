import SwiftUI

@main
struct SwitchboardApp: App {
    @State private var store = HueStore.make()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .preferredColorScheme(.dark)
        }
    }
}
