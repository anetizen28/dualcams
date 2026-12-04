import SwiftUI

@main
struct SwitchCam60App: App {
    init() {
        // Значения по умолчанию для @AppStorage и для движков, которые читают UserDefaults напрямую.
        AppSettings.registerDefaults()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}
