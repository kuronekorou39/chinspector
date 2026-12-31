import SwiftUI

@main
struct ChinspectorApp: App {
    @State private var store = ScanStore()

    var body: some Scene {
        WindowGroup {
            HomeView(store: store)
        }
    }
}
