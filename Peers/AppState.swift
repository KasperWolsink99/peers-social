import Combine
import Foundation

enum ProfileState {
    case loading
    case needsProfile(errorMessage: String? = nil)
    case ready(Profile)
    case failed(String)
}

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var profileState: ProfileState = .loading
    @Published private(set) var posts: [Post] = []
    @Published private(set) var profiles: [UUID: Profile] = [:]
    @Published private(set) var postImages: [UUID: Data] = [:]
    @Published private(set) var likeCounts: [UUID: Int] = [:]
    @Published private(set) var likedPostIds: Set<UUID> = []
    @Published private(set) var commentsByPost: [UUID: [Comment]] = [:]
    @Published private(set) var connectionCount = 0
    @Published private(set) var postErrorMessage: String?

    private var profileRepository: ProfileRepositoryProtocol?
    private var postRepository: PostRepositoryProtocol?
    private var interactionRepository: InteractionRepositoryProtocol?
    private var connectionRepository: ConnectionRepositoryProtocol?

    init() {
        bootstrapDatabase()
    }

    func saveProfile(username: String, name: String, bio: String) {
        guard let profileRepository else {
            profileState = .failed("The database is unavailable.")
            return
        }

        let profile = Profile(
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            bio: bio.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        do {
            try profileRepository.saveCurrent(profile)
            profileState = .ready(profile)
            loadProfiles()
            loadPosts()
        } catch {
            profileState = .needsProfile(errorMessage: error.localizedDescription)
        }
    }

    func retryLoading() {
        if profileRepository == nil {
            bootstrapDatabase()
        } else {
            loadProfile()
        }
    }

    @discardableResult
    func savePost(description: String, imageData: Data, posterId: UUID) -> Bool {
        guard let postRepository else {
            postErrorMessage = "The database is unavailable."
            return false
        }

        let post = Post(
            posterId: posterId,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            imageId: UUID()
        )

        do {
            try postRepository.saveImage(imageData, id: post.imageId)
            try postRepository.save(post)
            postImages[post.imageId] = imageData
            posts.insert(post, at: 0)
            postErrorMessage = nil
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    func reloadPosts() {
        loadPosts()
    }

    func clearPostError() {
        postErrorMessage = nil
    }

    func toggleLike(postId: UUID, profileId: UUID) {
        guard let interactionRepository else {
            postErrorMessage = "The database is unavailable."
            return
        }

        let shouldLike = !likedPostIds.contains(postId)
        do {
            try interactionRepository.setLiked(shouldLike, postId: postId, profileId: profileId)
            if shouldLike {
                likedPostIds.insert(postId)
                likeCounts[postId, default: 0] += 1
            } else {
                likedPostIds.remove(postId)
                likeCounts[postId] = max(0, likeCounts[postId, default: 0] - 1)
            }
            postErrorMessage = nil
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func addComment(to postId: UUID, body: String, authorId: UUID) -> Bool {
        guard let interactionRepository else {
            postErrorMessage = "The database is unavailable."
            return false
        }

        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else { return false }

        let comment = Comment(postId: postId, authorId: authorId, body: trimmedBody)
        do {
            try interactionRepository.addComment(comment)
            commentsByPost[postId, default: []].append(comment)
            postErrorMessage = nil
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    func deleteComment(_ comment: Comment, currentProfileId: UUID) {
        guard comment.authorId == currentProfileId, let interactionRepository else { return }

        do {
            try interactionRepository.deleteComment(id: comment.id, authorId: currentProfileId)
            commentsByPost[comment.postId]?.removeAll { $0.id == comment.id }
            postErrorMessage = nil
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

#if DEBUG
    func loadSampleData() {
        guard
            let profileRepository,
            let postRepository,
            let interactionRepository,
            let connectionRepository,
            case .ready(let currentProfile) = profileState
        else {
            postErrorMessage = "The database is unavailable."
            return
        }

        do {
            try FixtureLoader.load(
                profileRepository: profileRepository,
                postRepository: postRepository,
                interactionRepository: interactionRepository,
                connectionRepository: connectionRepository,
                currentProfileId: currentProfile.id
            )
            loadProfiles()
            loadPosts()
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }
#endif

    private func bootstrapDatabase() {
        do {
            let databaseManager = try DatabaseManager()
            profileRepository = ProfileRepository(database: databaseManager.connection)
            postRepository = PostRepository(database: databaseManager.connection)
            interactionRepository = InteractionRepository(database: databaseManager.connection)
            connectionRepository = ConnectionRepository(database: databaseManager.connection)
            loadProfile()
        } catch {
            profileRepository = nil
            postRepository = nil
            interactionRepository = nil
            connectionRepository = nil
            profileState = .failed(error.localizedDescription)
        }
    }

    private func loadProfile() {
        guard let profileRepository else {
            profileState = .failed("The database is unavailable.")
            return
        }

        profileState = .loading

        do {
            if let profile = try profileRepository.loadCurrentProfile() {
                profileState = .ready(profile)
                loadProfiles()
                loadPosts()
            } else {
                profileState = .needsProfile()
            }
        } catch {
            profileState = .failed(error.localizedDescription)
        }
    }

    private func loadProfiles() {
        guard let profileRepository else { return }

        do {
            profiles = Dictionary(uniqueKeysWithValues: try profileRepository.loadProfiles().map { ($0.id, $0) })
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

    private func loadPosts() {
        guard let postRepository, let connectionRepository else {
            postErrorMessage = "The database is unavailable."
            return
        }

        guard case .ready(let currentProfile) = profileState else { return }

        do {
            let connections = try connectionRepository.loadConnections(profileId: currentProfile.id)
            connectionCount = connections.count
            let feedProfileIds = Set(
                connections.map(\.connectedProfileId) + [currentProfile.id]
            )
            let loadedPosts = try postRepository.loadPosts(for: feedProfileIds)
            var loadedImages: [UUID: Data] = [:]

            for post in loadedPosts {
                if let data = try postRepository.loadImage(id: post.imageId) {
                    loadedImages[post.imageId] = data
                }
            }

            posts = loadedPosts
            postImages = loadedImages
            postErrorMessage = nil
            loadInteractions()
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

    private func loadInteractions() {
        guard let interactionRepository else { return }

        do {
            let likes = try interactionRepository.loadLikes()
            likeCounts = Dictionary(grouping: likes, by: \.postId).mapValues(\.count)

            if case .ready(let profile) = profileState {
                likedPostIds = Set(likes.lazy.filter { $0.profileId == profile.id }.map(\.postId))
            } else {
                likedPostIds = []
            }

            commentsByPost = Dictionary(
                grouping: try interactionRepository.loadComments(),
                by: \.postId
            )
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }
}
