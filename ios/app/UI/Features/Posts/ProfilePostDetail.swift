import SwiftUI

struct ProfilePostDetail: View {
    let post: Post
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
                    imageData: appState.postImages[post.imageId],
                    profile: profile,
                    currentProfile: currentProfile,
                    appState: appState
                )
                .padding(.vertical, 18)
            }
        }
        .onChange(of: appState.posts.contains { $0.id == post.id }) { exists in
            if !exists { dismiss() }
        }
        .navigationTitle("Post")
        .navigationBarTitleDisplayMode(.inline)
    }
}
