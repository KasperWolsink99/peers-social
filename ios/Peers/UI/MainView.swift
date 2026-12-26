import SwiftUI

struct MainView: View {
    @ObservedObject var appState: AppState
    let profile: Profile

    @State private var tab = 0
    @State private var feedVisit = 0
    @State private var activityVisible = false
    @State private var visitSeen: Int64 = 0
    @State private var activityError: String?

    private func recordVisit() {
        do {
            if tab == 0 { try appState.closePostBatch() }
            if tab == 2 && activityVisible { try appState.markActivitySeen(appState.activity.latest) }
        } catch { activityError = error.localizedDescription }
    }

    var body: some View {
        TabView(selection: $tab) {
            FeedView(appState: appState, profile: profile)
                .id(feedVisit)
                .tabItem {
                    Label("Feed", systemImage: "house.fill")
                }
                .tag(0)
            NearbyView(appState: appState)
                .tabItem {
                    Label("Nearby", systemImage: "dot.radiowaves.left.and.right")
                }
                .tag(1)
            ActivityView(appState: appState, profile: profile, seen: visitSeen, visible: $activityVisible) {
                appState.showNewPosts()
                feedVisit += 1
                tab = 0
            }
            .tabItem { Label("Activity", systemImage: "bell.fill") }
            .badge(appState.activity.unseen ? Text("•") : nil)
            .tag(2)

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
                .tag(3)
        }
        .onAppear { recordVisit() }
        .onChange(of: tab) { selection in
            if selection == 2 { visitSeen = appState.activity.seen }
            recordVisit()
        }
        .onChange(of: activityVisible) { visible in
            if visible && tab == 2 { recordVisit() }
        }
        .onChange(of: appState.activity.latest) { _ in
            if tab == 2 { recordVisit() }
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
