import SwiftUI

@main
struct RawSlimApp: App {
    @State private var runner = Runner()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(runner: runner).task { await runner.open() }
                .onChange(of: scenePhase) { _, now in if now == .active { Task { await runner.lookAgain() } } }
        }
    }
}
