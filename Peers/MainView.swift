import SwiftUI
import UIKit

struct MainView: View {
    @ObservedObject var appState: AppState
    let profile: Profile
    @State private var isCreatingPost = false

    var body: some View {
        NavigationStack {
            ZStack {
                PeersBackground()

                if appState.posts.isEmpty {
                    VStack(spacing: 18) {
                        ZStack {
                            Circle()
                                .fill(PeersTheme.accentSoft)
                                .frame(width: 112, height: 112)
                            Image(systemName: "photo.stack.fill")
                                .font(.system(size: 42, weight: .medium))
                                .foregroundStyle(PeersTheme.accent)
                        }

                        Text("Start the conversation")
                            .font(.title2.bold())

                        Text("Share a moment and give your nearby\npeers something to talk about.")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)

                        Button {
                            appState.clearPostError()
                            isCreatingPost = true
                        } label: {
                            Label("Share your first post", systemImage: "plus")
                        }
                        .buttonStyle(PeersPrimaryButtonStyle())
                        .padding(.top, 8)
                    }
                    .padding(28)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 18) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("YOUR CIRCLE")
                                        .font(.caption2.bold())
                                        .tracking(1.2)
                                        .foregroundStyle(PeersTheme.accent)
                                    Text("Latest moments")
                                        .font(.title2.bold())
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 20)

                            ForEach(appState.posts, id: \.id) { post in
                                PostCard(
                                    post: post,
                                    imageData: appState.postImages[post.imageId],
                                    profile: appState.profiles[post.posterId]
                                )
                            }
                        }
                        .padding(.vertical, 18)
                    }
                    .refreshable {
                        appState.reloadPosts()
                    }
                }
            }
            .navigationTitle("Peers")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
#if DEBUG
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button {
                            appState.loadSampleData()
                        } label: {
                            Label("Load sample posts", systemImage: "person.3.fill")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Development options")
                }
#endif
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        appState.clearPostError()
                        isCreatingPost = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.body.bold())
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(PeersTheme.accent, in: Circle())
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
        .tint(PeersTheme.accent)
    }
}

private struct PostCard: View {
    let post: Post
    let imageData: Data?
    let profile: Profile?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                PeerAvatar(name: profile?.name ?? "Peer")

                VStack(alignment: .leading, spacing: 1) {
                    Text(profile?.name ?? "Peer")
                        .font(.subheadline.bold())
                    if let profile {
                        Text("@\(profile.username)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)

            if let imageData, let image = UIImage(data: imageData) {
                Color.clear
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            } else {
                ZStack {
                    Color.secondary.opacity(0.12)
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
                .aspectRatio(4.0 / 3.0, contentMode: .fit)
            }

            if !post.description.isEmpty {
                Text(post.description)
                    .font(.body)
                    .lineSpacing(3)
                    .padding(16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PeersTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(PeersTheme.border))
        .shadow(color: .black.opacity(0.05), radius: 16, y: 8)
        .padding(.horizontal, 16)
    }
}
