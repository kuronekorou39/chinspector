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

extension Bundle {
    var displayVersion: String {
        let number = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(number)(ビルド \(build))"
    }
}
