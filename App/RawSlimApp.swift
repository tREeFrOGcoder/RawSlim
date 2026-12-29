import SwiftUI

@main
struct RawSlimApp: App {
    @State private var runner = Runner()

    var body: some Scene {
        WindowGroup {
            ContentView(runner: runner).task { await runner.open() }
        }
    }
}
