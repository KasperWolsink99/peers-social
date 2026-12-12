import SwiftUI
import UIKit

struct PostCard: View {
    let post: Post
    let profile: Profile
    let currentProfile: Profile
    @ObservedObject var appState: AppState
    @State private var pictureIndex = 0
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

            if post.images.count == 1 {
                picture(post.images[0])
                    .aspectRatio(ImagePolicy.Frame.post.aspectRatio, contentMode: .fit)
            } else {
                TabView(selection: $pictureIndex) {
                    ForEach(Array(post.images.enumerated()), id: \.element.id) { index, image in
                        picture(image).tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .aspectRatio(ImagePolicy.Frame.post.aspectRatio, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    Text("\(pictureIndex + 1) / \(post.images.count)")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(12)
                        .allowsHitTesting(false)
                }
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
                        Text(appState.profiles[latestComment.authorId]?.name ?? "Peer")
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

    private func picture(_ image: PostImage) -> some View {
        Color.secondary.opacity(0.12)
            .overlay {
                if let data = appState.postImages[image.id], let decoded = UIImage(data: data) {
                    Image(uiImage: decoded)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .accessibilityLabel("Picture \((post.images.firstIndex { $0.id == image.id } ?? 0) + 1) of \(post.images.count)")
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

            Text(profile.name)
                .font(.subheadline.bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }
}
