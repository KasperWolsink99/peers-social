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
    @Published private(set) var profiles: [ProfileID: Profile] = [:]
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
    private let identityService = IdentityService()
    private var entityFactory: SignedEntityFactory?
    private var likeSequences: [UUID: UInt64] = [:]

    init() {
        bootstrapDatabase()
    }

    func saveProfile(username: String, name: String, bio: String) {
        guard let profileRepository else {
            profileState = .failed("The database is unavailable.")
            return
        }

        do {
            let identity = try identityService.loadIdentity() ?? identityService.createIdentity()
            let factory = SignedEntityFactory(identity: identity)
            let profile = try factory.profile(
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                bio: bio.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            try profileRepository.saveCurrent(profile)
            entityFactory = factory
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
    func savePost(description: String, imageData: Data, posterId: ProfileID) -> Bool {
        guard let postRepository, let entityFactory else {
            postErrorMessage = "The database or signing key is unavailable."
            return false
        }

        do {
            let post = try entityFactory.post(
                description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                imageData: imageData
            )
            guard post.posterId == posterId else { throw IdentityError.missingPrivateKey }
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

    func toggleLike(postId: UUID, profileId: ProfileID) {
        guard let interactionRepository, let entityFactory else {
            postErrorMessage = "The database or signing key is unavailable."
            return
        }

        let shouldLike = !likedPostIds.contains(postId)
        do {
            let like = try entityFactory.like(
                postId: postId,
                isLiked: shouldLike,
                sequence: likeSequences[postId, default: 0] + 1
            )
            guard like.profileId == profileId else { throw IdentityError.missingPrivateKey }
            try interactionRepository.save(like)
            likeSequences[postId] = like.sequence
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
    func addComment(to postId: UUID, body: String, authorId: ProfileID) -> Bool {
        guard let interactionRepository, let entityFactory else {
            postErrorMessage = "The database or signing key is unavailable."
            return false
        }

        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else { return false }

        do {
            let comment = try entityFactory.comment(postId: postId, body: trimmedBody)
            guard comment.authorId == authorId else { throw IdentityError.missingPrivateKey }
            try interactionRepository.addComment(comment)
            commentsByPost[postId, default: []].append(comment)
            postErrorMessage = nil
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    func deleteComment(_ comment: Comment, currentProfileId: ProfileID) {
        guard comment.authorId == currentProfileId,
              let interactionRepository, let entityFactory else { return }

        do {
            try interactionRepository.deleteComment(try entityFactory.deletion(for: comment))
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
            let entityFactory,
            case .ready = profileState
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
                currentFactory: entityFactory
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
                guard SignedEntityVerifier.verify(profile) else {
                    throw AppStateError.invalidCurrentProfile
                }
                guard let identity = try identityService.loadIdentity(),
                      identity.profileId == profile.id else {
                    throw IdentityError.missingPrivateKey
                }
                entityFactory = SignedEntityFactory(identity: identity)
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
            likeCounts = Dictionary(grouping: likes.filter(\.isLiked), by: \.postId).mapValues(\.count)
            if case .ready(let profile) = profileState {
                likeSequences = Dictionary(
                    uniqueKeysWithValues: likes.lazy
                        .filter { $0.profileId == profile.id }
                        .map { ($0.postId, $0.sequence) }
                )
                likedPostIds = Set(likes.lazy.filter { $0.profileId == profile.id && $0.isLiked }.map(\.postId))
            } else {
                likeSequences = [:]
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

private enum AppStateError: LocalizedError {
    case invalidCurrentProfile

    var errorDescription: String? {
        "The saved profile signature is invalid."
    }
}
