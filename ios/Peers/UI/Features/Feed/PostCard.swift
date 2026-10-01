import SwiftUI
import UIKit

struct PostCard: View {
    let post: Post
    let imageData: Data?
    let profile: Profile
    let currentProfile: Profile
    @ObservedObject var appState: AppState
    @State private var isShowingComments = false
    @State private var isConfirmingDeletion = false

    private var authorIntroducers: [Profile] {
        appState.introducers(for: profile.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                postAuthor
                if post.posterId == currentProfile.id {
                    Menu {
                        Button("Delete", role: .destructive) { isConfirmingDeletion = true }
                    } label: {
                        Image(systemName: "ellipsis")
                            .padding(16)
                    }
                    .accessibilityLabel("Post options")
                }
            }

            if let imageData, let image = UIImage(data: imageData) {
                Color.clear
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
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

            Text(
                post.createdAt,
                format: .dateTime.day().month(.abbreviated).year().hour().minute()
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 16)
            .padding(.top, 10)

            if !authorIntroducers.isEmpty {
                ConnectionIntroducersView(
                    profiles: authorIntroducers,
                    photoData: appState.profilePhotoData
                )
                .padding(.horizontal, 16)
                .padding(.top, 12)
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
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(PeersTheme.border)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.05), radius: 16, y: 8)
        .padding(.horizontal, 16)
        .alert("Are you sure you want to delete this post?", isPresented: $isConfirmingDeletion) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) { appState.deletePost(post) }
        } message: {
            Text("This will also delete its likes and comments. This cannot be undone.")
        }
        .sheet(isPresented: $isShowingComments) {
            CommentsView(
                post: post,
                currentProfile: currentProfile,
                appState: appState
            )
        }
    }

    private var postAuthor: some View {
        NavigationLink {
            ProfileView(
                profile: profile,
                currentProfile: currentProfile,
                appState: appState
            )
        } label: {
            authorLabel
                .padding(16)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens profile")
    }

    private var authorLabel: some View {
        HStack(spacing: 10) {
            PeerAvatar(name: profile.name,
                       imageData: appState.profilePhoto(for: profile.id))

            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name)
                    .font(.subheadline.bold())
                Text("@\(profile.username)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }
}
