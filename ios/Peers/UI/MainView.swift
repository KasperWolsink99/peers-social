import SwiftUI

struct FeedTabTaps {
    private var lastTap: TimeInterval?

    mutating func record(isFeed: Bool, now: TimeInterval) -> Bool {
        let doubleTap = isFeed && lastTap.map { now - $0 <= 0.35 } == true
        lastTap = isFeed && !doubleTap ? now : nil
        return doubleTap
    }
}

struct MainView: View {
    @ObservedObject var appState: AppState
    let profile: Profile

    private enum Tab { case feed, nearby, profile }
    @State private var selectedTab = Tab.feed
    @State private var feedTaps = FeedTabTaps()
    @State private var scrollRequest = 0

    var body: some View {
        TabView(selection: Binding(
            get: { selectedTab },
            set: { tab in
                selectedTab = tab
                if feedTaps.record(isFeed: tab == .feed, now: ProcessInfo.processInfo.systemUptime) {
                    scrollRequest += 1
                }
            }
        )) {
            FeedView(appState: appState, profile: profile, scrollRequest: scrollRequest)
                .tabItem {
                    Label("Feed", systemImage: "house.fill")
                }
                .tag(Tab.feed)

            NearbyView(appState: appState)
                .tabItem {
                    Label("Nearby", systemImage: "dot.radiowaves.left.and.right")
                }
                .tag(Tab.nearby)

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
                .tag(Tab.profile)
        }
        .tint(PeersTheme.accent)
    }
}
