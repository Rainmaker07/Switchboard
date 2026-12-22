import SwiftUI

@main
struct SwitchboardApp: App {
    @State private var store = HomeStore.make()
    @State private var sensors = SensorStore.make()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(sensors)
                .preferredColorScheme(.dark)
        }
    }
}
