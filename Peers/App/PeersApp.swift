import SwiftUI

@main
struct PeersApp: App {
    @StateObject private var appState = AppComposition.makeAppState()

    var body: some Scene {
        WindowGroup {
            ContentView(appState: appState)
        }
    }
}
