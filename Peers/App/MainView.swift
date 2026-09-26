import SwiftUI

struct MainView: View {
    @ObservedObject var appState: AppState
    let profile: Profile

    var body: some View {
        TabView {
            FeedView(appState: appState, profile: profile)
                .tabItem {
                    Label("Feed", systemImage: "house.fill")
                }

            NearbyView(appState: appState, nearbyService: appState.nearbyService)
                .tabItem {
                    Label("Nearby", systemImage: "dot.radiowaves.left.and.right")
                }

            NavigationStack {
                ProfileView(
                    profile: profile,
                    currentProfile: profile,
                    appState: appState
                )
            }
                .tabItem {
                    Label("Profile", systemImage: "person.crop.circle.fill")
                }
        }
        .tint(PeersTheme.accent)
    }
}
