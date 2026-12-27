import SwiftUI

struct CommentsView: View {
    let post: Post
    let currentProfile: Profile
    @ObservedObject var appState: AppState

    @Environment(\.dismiss) private var dismiss
    @State private var commentBody = ""
    @State private var commentToDelete: Comment?
    @State private var isConfirmingDeletion = false

    private var comments: [Comment] {
        appState.commentsByPost[post.id, default: []]
    }

    var body: some View {
        ZStack {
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
                    HStack {
                        VStack(alignment: .leading, spacing: 0) {
                            commentRow(comment)
                            let likers = appState.commentLikers[comment.id, default: []]
                            let liked = likers.contains(currentProfile.id)
                            Button {
                                appState.toggleLike(postId: post.id, profileId: currentProfile.id, commentId: comment.id)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: liked ? "heart.fill" : "heart")
                                    if !likers.isEmpty { Text("\(likers.count)") }
                                }
                                .foregroundStyle(liked ? Color.red : Color.secondary)
                                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                            }
                            .buttonStyle(.borderless)
                            .padding(.leading, 48)
                            .accessibilityLabel(liked ? "Unlike comment" : "Like comment")
                            .accessibilityValue("\(likers.count) likes")
                        }
                        if comment.authorId == currentProfile.id {
                            Menu {
                                Button("Delete", role: .destructive) { confirmDeletion(comment) }
                            } label: {
                                Image(systemName: "ellipsis").padding(8)
                            }
                            .accessibilityLabel("Comment options")
                        }
                    }
                    .swipeActions(allowsFullSwipe: false) {
                        if comment.authorId == currentProfile.id {
                            Button("Delete") { confirmDeletion(comment) }
                                .tint(.red)
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .alert("Are you sure you want to delete this comment?", isPresented: $isConfirmingDeletion) {
            Button("Cancel", role: .cancel) { commentToDelete = nil }
            Button("Delete", role: .destructive) {
                if let commentToDelete {
                    appState.deleteComment(commentToDelete, currentProfileId: currentProfile.id)
                }
                commentToDelete = nil
            }
        } message: {
            Text("This cannot be undone.")
        }
        .onChange(of: appState.visible(post.id)) { exists in
            if !exists { dismiss() }
        }
        .navigationTitle("Comments")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let error = appState.postErrorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }
                commentComposer
            }
            .background(.bar)
        }
    }

    private var commentComposer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Add a comment…", text: $commentBody, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .textCounter(commentBody, .comment)

            Button {
                if appState.addComment(
                    to: post.id,
                    body: commentBody,
                    authorId: currentProfile.id
                ) {
                    commentBody = ""
                }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title)
                    .foregroundStyle(PeersTheme.accent)
            }
            .disabled(!TextLimit.comment.accepts(commentBody))
            .accessibilityLabel("Send comment")
        }
        .padding()
    }

    private func confirmDeletion(_ comment: Comment) {
        commentToDelete = comment
        isConfirmingDeletion = true
    }

    @ViewBuilder
    private func commentRow(_ comment: Comment) -> some View {
        if let profile = appState.profiles[comment.authorId] {
            NavigationLink {
                ProfileView(profile: profile, currentProfile: currentProfile,
                            appState: appState)
            } label: {
                CommentRow(comment: comment, profile: profile,
                           imageData: appState.profilePhoto(for: profile.id))
            }
            .accessibilityHint("Opens profile")
        } else {
            CommentRow(comment: comment, profile: nil, imageData: nil)
        }
    }
}
