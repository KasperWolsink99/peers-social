import SwiftUI

struct ProfilePostDetail: View {
    let post: Post
    let profile: Profile
    let currentProfile: Profile
    @ObservedObject var appState: AppState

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
        .navigationTitle("Post")
        .navigationBarTitleDisplayMode(.inline)
    }
}
