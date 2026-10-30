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
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About DeepCW") { AboutPanel.show() }
            }
        }
    }
}
