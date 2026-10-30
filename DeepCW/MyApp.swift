import SwiftUI

@main struct MyApp: App {
    init() {
        #if DEBUG
        DebugFileDecode.runIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowToolbarStyle(.unified)
    }
}
