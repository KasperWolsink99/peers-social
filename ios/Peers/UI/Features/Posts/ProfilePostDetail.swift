import SwiftUI

struct ProfilePostDetail: View {
    let post: Post
    let receivedAt: Date
    let profile: Profile
    let currentProfile: Profile
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            PeersBackground()

            ScrollView {
                PostCard(
                    post: post,
                    receivedAt: receivedAt,
                    profile: profile,
                    currentProfile: currentProfile,
                    appState: appState
                )
                .padding(.vertical, 18)
            }
        }
        .onAppear { appState.showDetail(post.id) }
        .onDisappear { appState.showDetail(nil) }
        .onChange(of: appState.visible(post.id)) { exists in
            if !exists { dismiss() }
        }
        .navigationTitle("Post")
        .navigationBarTitleDisplayMode(.inline)
    }
}
