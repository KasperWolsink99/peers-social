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

    private enum Tab { case feed, nearby, activity, profile }
    @State private var selectedTab = Tab.feed
    @State private var feedTaps = FeedTabTaps()
    @State private var scrollRequest = 0

    @State private var feedVisit = 0
    @State private var activityVisible = false
    @State private var visitSeen: Int64 = 0
    @State private var activityError: String?

    private func recordVisit() {
        do {
            if selectedTab == .feed { try appState.closePostBatch() }
            if selectedTab == .activity && activityVisible { try appState.markActivitySeen(appState.activity.latest) }
        } catch { activityError = error.localizedDescription }
    }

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
                .id(feedVisit)
                .tabItem {
                    Label("Feed", systemImage: "house.fill")
                }
                .tag(Tab.feed)

            NearbyView(appState: appState)
                .tabItem {
                    Label("Nearby", systemImage: "dot.radiowaves.left.and.right")
                }
                .tag(Tab.nearby)
            ActivityView(appState: appState, profile: profile, seen: visitSeen, visible: $activityVisible) {
                appState.showNewPosts()
                feedVisit += 1
                selectedTab = .feed
            }
            .tabItem { Label("Activity", systemImage: "bell.fill") }
            .badge(appState.activity.unseen ? Text("•") : nil)
            .tag(Tab.activity)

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
        .onAppear { recordVisit() }
        .onChange(of: selectedTab) { selection in
            if selection == .activity { visitSeen = appState.activity.seen }
            recordVisit()
        }
        .onChange(of: activityVisible) { visible in
            if visible && selectedTab == .activity { recordVisit() }
        }
        .onChange(of: appState.activity.latest) { _ in
            if selectedTab == .activity { recordVisit() }
        }
        .alert("Couldn’t save activity", isPresented: Binding(
            get: { activityError != nil }, set: { if !$0 { activityError = nil } }
        )) {
            Button("Try Again") { recordVisit() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(activityError ?? "") }
        .tint(PeersTheme.accent)
    }
}
