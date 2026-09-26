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
                                    profile: appState.profiles[post.posterId],
                                    currentProfile: profile,
                                    appState: appState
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
    let currentProfile: Profile
    @ObservedObject var appState: AppState
    @State private var isShowingComments = false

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
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
            }

            HStack(spacing: 22) {
                Button {
                    appState.toggleLike(postId: post.id, profileId: currentProfile.id)
                } label: {
                    Label(
                        "\(appState.likeCounts[post.id, default: 0])",
                        systemImage: appState.likedPostIds.contains(post.id) ? "heart.fill" : "heart"
                    )
                    .foregroundStyle(appState.likedPostIds.contains(post.id) ? .red : .primary)
                }
                .accessibilityLabel(appState.likedPostIds.contains(post.id) ? "Unlike post" : "Like post")

                Button {
                    isShowingComments = true
                } label: {
                    Label(
                        "\(appState.commentsByPost[post.id, default: []].count)",
                        systemImage: "bubble.left"
                    )
                }
                .foregroundStyle(.primary)

                Spacer()
            }
            .font(.subheadline.weight(.semibold))
            .padding(16)

            if let latestComment = appState.commentsByPost[post.id]?.last {
                Button {
                    isShowingComments = true
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(appState.profiles[latestComment.authorId]?.username ?? "peer")
                            .fontWeight(.semibold)
                        Text(latestComment.body)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PeersTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(PeersTheme.border))
        .shadow(color: .black.opacity(0.05), radius: 16, y: 8)
        .padding(.horizontal, 16)
        .sheet(isPresented: $isShowingComments) {
            CommentsView(
                post: post,
                currentProfile: currentProfile,
                appState: appState
            )
        }
    }
}

private struct CommentsView: View {
    let post: Post
    let currentProfile: Profile
    @ObservedObject var appState: AppState

    @Environment(\.dismiss) private var dismiss
    @State private var commentBody = ""

    private var comments: [Comment] {
        appState.commentsByPost[post.id, default: []]
    }

    var body: some View {
        NavigationStack {
            Group {
                if comments.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 36))
                            .foregroundStyle(PeersTheme.accent)
                        Text("No Comments Yet")
                            .font(.title3.bold())
                        Text("Be the first to join the conversation.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(comments) { comment in
                        CommentRow(
                            comment: comment,
                            profile: appState.profiles[comment.authorId]
                        )
                        .swipeActions {
                            if comment.authorId == currentProfile.id {
                                Button("Delete", role: .destructive) {
                                    appState.deleteComment(comment, currentProfileId: currentProfile.id)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Comments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Add a comment…", text: $commentBody, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)

                    Button {
                        if appState.addComment(
                            to: post.id,
                            body: commentBody,
                            authorId: currentProfile.id
                        ) {
                            commentBody = ""
                            dismiss()
                        }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title)
                            .foregroundStyle(PeersTheme.accent)
                    }
                    .disabled(commentBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send comment")
                }
                .padding()
                .background(.bar)
            }
        }
    }
}

private struct CommentRow: View {
    let comment: Comment
    let profile: Profile?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PeerAvatar(name: profile?.name ?? "Peer", size: 36)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(profile?.name ?? "Peer")
                        .font(.subheadline.bold())
                    Spacer()
                    Text(comment.createdAt, style: .relative)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(comment.body)
                    .font(.subheadline)
            }
        }
        .padding(.vertical, 4)
    }
}
