import SwiftUI

struct ContentView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        ZStack {
            PeersBackground()

            switch appState.profileState {
            case .loading:
                VStack(spacing: 18) {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(PeersTheme.accent)
                    ProgressView().tint(PeersTheme.accent)
                    Text("Finding your peers…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }

            case .needsProfile(let errorMessage):
                ProfileCreationView(errorMessage: errorMessage) { username, name, bio, imageData, visibility in
                    appState.saveProfile(username: username, name: name, bio: bio, imageData: imageData,
                                         postVisibility: visibility)
                }

            case .ready(let profile):
                MainView(appState: appState, profile: profile)

            case .failed(let message):
                VStack(spacing: 18) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(.orange)
                        .frame(width: 72, height: 72)
                        .background(.orange.opacity(0.12), in: Circle())

                    Text("Something went wrong")
                        .font(.title2.bold())

                    Text(message)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)

                    Button("Try Again") { appState.retryLoading() }
                        .buttonStyle(PeersPrimaryButtonStyle())
                }
                .padding(28)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .padding(24)
            }
        }
        .tint(PeersTheme.accent)
    }
}
