import SwiftUI

struct ProfileView: View {
    let profile: Profile
    let currentProfile: Profile
    @ObservedObject var appState: AppState
    @State private var isCreatingPost = false
    @State private var isEditingProfile = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    @State private var posts: [FeedRow] = []

    private var isCurrentProfile: Bool {
        profile.id == currentProfile.id
    }

    private var postsAreAvailable: Bool {
        isCurrentProfile || appState.profileDistances[profile.id] != nil
    }

    var body: some View {
        ZStack {
            PeersBackground()

            ScrollView {
                VStack(spacing: 24) {
                    profileHeader

                    Divider()
                        .padding(.horizontal, 20)

                    if !postsAreAvailable {
                        unavailableState
                    } else if posts.isEmpty {
                        emptyState
                    } else {
                        LazyVGrid(columns: columns, spacing: 2) {
                            ForEach(posts, id: \.post.id) { row in
                                NavigationLink {
                                    ProfilePostDetail(
                                        post: row.post,
                                        receivedAt: row.receivedAt,
                                        profile: profile,
                                        currentProfile: currentProfile,
                                        appState: appState
                                    )
                                } label: {
                                    PostGridThumbnail(
                                        picture: row.post.images[0], appState: appState,
                                        description: row.post.description
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .onDisappear { appState.closeGrid(profile.id) }
        .task(id: appState.postRevision) { posts = appState.profilePosts(profile.id) }
        .navigationTitle(isCurrentProfile ? "Profile" : profile.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if isCurrentProfile {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        ForEach(PostVisibility.allCases) { visibility in
                            Button {
                                appState.updatePostVisibility(visibility)
                            } label: {
                                if profile.postVisibility == visibility {
                                    Label(visibility.title, systemImage: "checkmark")
                                } else {
                                    Text(visibility.title)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "person.3")
                    }
                    .accessibilityLabel("Post visibility")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        presentPostCreator()
                    } label: {
                        Image(systemName: "plus")
                            .font(.body.bold())
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(PeersTheme.accent, in: Circle())
                    }
                    .accessibilityLabel("Create post")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        appState.clearPostError()
                        isEditingProfile = true
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .accessibilityLabel("Edit profile")
                }
            }
        }
        .overlay(alignment: .bottom) { FeedRetryBanner(appState: appState) }
        .sheet(isPresented: $isCreatingPost) {
            CreatePostView(errorMessage: appState.postErrorMessage) { description, imageData in
                appState.savePost(
                    description: description,
                    imageData: imageData,
                    posterId: currentProfile.id
                )
            }
        }
        .sheet(isPresented: $isEditingProfile) {
            EditProfileView(
                profile: profile,
                currentImageData: appState.profilePhoto(for: profile.id),
                errorMessage: appState.postErrorMessage
            ) { bio, imageData in
                appState.updateProfile(bio: bio, newImageData: imageData)
            }
        }
        .alert(
            "Unable to Load Posts",
            isPresented: Binding(
                get: {
                    appState.postErrorMessage != nil && !isCreatingPost && !isEditingProfile
                },
                set: { isPresented in
                    if !isPresented {
                        appState.clearPostError()
                    }
                }
            )
        ) {
            Button("Try Again") { appState.reloadPosts() }
            Button("OK", role: .cancel) {}
        } message: {
            Text(appState.postErrorMessage ?? "An unknown error occurred.")
        }
    }

    private var profileHeader: some View {
        HStack(alignment: .top, spacing: 18) {
            PeerAvatar(name: profile.name, size: 76,
                       imageData: appState.profilePhoto(for: profile.id))

            VStack(alignment: .leading, spacing: 5) {
                Text(profile.name)
                    .font(.title2.bold())
                Text(String(profile.id.prefix(8)))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                ConnectionIntroducersView(
                    profiles: appState.introducers(for: profile.id),
                    photoData: appState.profilePhotoData
                )
                if !profile.bio.isEmpty {
                    Text(profile.bio)
                        .font(.subheadline)
                        .padding(.top, 3)
                }
                HStack(spacing: 18) {
                    profileStat(value: posts.count, label: "Posts")
                    NavigationLink {
                        ProfileConnectionsView(
                            profile: profile,
                            currentProfile: currentProfile,
                            appState: appState
                        )
                    } label: {
                        profileStat(value: profile.connectionCount, label: "Connections")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("View \(profile.connectionCount) connections")
                }
                    .padding(.top, 5)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    private func profileStat(value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(value)")
                .font(.subheadline.bold())
                .foregroundStyle(.primary)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 36))
                .foregroundStyle(PeersTheme.accent)
            Text("No Posts Yet")
                .font(.title3.bold())
            Text(isCurrentProfile
                 ? "Share your first moment to start your profile grid."
                 : "\(profile.name) has no posts visible to you.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if isCurrentProfile {
                Button("Create your first post") {
                    presentPostCreator()
                }
                .buttonStyle(PeersPrimaryButtonStyle())
                .padding(.top, 6)
            }
        }
        .padding(28)
    }

    private var unavailableState: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.system(size: 36))
                .foregroundStyle(PeersTheme.accent)
            Text("Posts unavailable")
                .font(.title3.bold())
            Text("\(profile.name) is outside your network. Their profile is available, but their posts are not shared with you.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(28)
    }

    private func presentPostCreator() {
        appState.clearPostError()
        isCreatingPost = true
    }
}
