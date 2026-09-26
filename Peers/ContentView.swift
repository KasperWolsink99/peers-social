import SwiftUI

struct ContentView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        switch appState.profileState {
        case .loading:
            ProgressView("Loading profile…")

        case .needsProfile(let errorMessage):
            ProfileCreationView(errorMessage: errorMessage) { username, name, bio in
                appState.saveProfile(username: username, name: name, bio: bio)
            }

        case .ready(let profile):
            MainView(appState: appState, profile: profile)

        case .failed(let message):
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)

                Text("Unable to Load Profile")
                    .font(.headline)

                Text(message)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)

                Button("Try Again") {
                    appState.retryLoading()
                }
            }
            .padding()
        }
    }
}
