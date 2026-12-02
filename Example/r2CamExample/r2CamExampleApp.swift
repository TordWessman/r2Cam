import SwiftUI
import r2Cam

@main
struct r2CamExampleApp: App {
    init() {
        R2CamLogger.shared.add(R2DebugLogger())
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
