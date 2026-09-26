import SwiftUI
import UIKit

struct MainView: View {
    @ObservedObject var appState: AppState
    let profile: Profile
    @State private var isCreatingPost = false

    var body: some View {
        NavigationStack {
            Group {
                if appState.posts.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 48))
                            .foregroundStyle(.secondary)

                        Text("No Posts Yet")
                            .font(.title2.bold())

                        Text("Share the first photo with your peers.")
                            .foregroundStyle(.secondary)

                        Button("Create Post") {
                            appState.clearPostError()
                            isCreatingPost = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 24) {
                            ForEach(appState.posts, id: \.id) { post in
                                PostCard(
                                    post: post,
                                    imageData: appState.postImages[post.imageId],
                                    profile: post.posterId == profile.id ? profile : nil
                                )
                            }
                        }
                        .padding(.vertical)
                    }
                    .refreshable {
                        appState.reloadPosts()
                    }
                }
            }
            .navigationTitle("Peers")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        appState.clearPostError()
                        isCreatingPost = true
                    } label: {
                        Image(systemName: "plus.square")
                    }
                    .accessibilityLabel("Create post")
                }
            }
            .sheet(isPresented: $isCreatingPost) {
                CreatePostView(errorMessage: appState.postErrorMessage) { description, imageData in
                    appState.savePost(
                        description: description,
                        imageData: imageData,
                        posterId: profile.id
                    )
                }
            }
            .alert(
                "Unable to Load Posts",
                isPresented: Binding(
                    get: { appState.postErrorMessage != nil && !isCreatingPost },
                    set: { isPresented in
                        if !isPresented {
                            appState.clearPostError()
                        }
                    }
                )
            ) {
                Button("Try Again") {
                    appState.reloadPosts()
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(appState.postErrorMessage ?? "An unknown error occurred.")
            }
        }
    }
}

private struct PostCard: View {
    let post: Post
    let imageData: Data?
    let profile: Profile?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)

                VStack(alignment: .leading, spacing: 1) {
                    Text(profile?.name ?? "Peer")
                        .font(.subheadline.weight(.semibold))
                    if let profile {
                        Text("@\(profile.username)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal)

            if let imageData, let image = UIImage(data: imageData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fill)
                    .clipped()
            } else {
                ZStack {
                    Color.secondary.opacity(0.12)
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
                .aspectRatio(1, contentMode: .fit)
            }

            if !post.description.isEmpty {
                Text(post.description)
                    .font(.body)
                    .padding(.horizontal)
            }
        }
    }
}
