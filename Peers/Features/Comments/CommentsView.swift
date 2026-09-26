import SwiftUI

struct CommentsView: View {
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
                        commentRow(comment)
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
        } else {
            CommentRow(comment: comment, profile: nil, imageData: nil)
        }
    }
}
