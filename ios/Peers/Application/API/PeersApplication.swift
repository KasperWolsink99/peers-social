import Combine
import Foundation

enum ProfileState {
    case loading
    case needsProfile(errorMessage: String? = nil)
    case ready(Profile)
    case failed(String)
}

/// Production application entry point, shared by presentation and future harness adapters.
/// Actions run on the main actor; state changes are published through Combine.
@MainActor
final class PeersApplication: ObservableObject {
    @Published private(set) var profileState: ProfileState = .loading
    @Published private(set) var posts: [Post] = []
    @Published private(set) var profiles: [ProfileID: Profile] = [:]
    @Published private(set) var postImages: [Data: Data] = [:]
    @Published private(set) var profilePhotoData: [ProfileID: Data] = [:]
    @Published private(set) var likeCounts: [UUID: Int] = [:]
    @Published private(set) var likedPostIds: Set<UUID> = []
    @Published private(set) var commentsByPost: [UUID: [Comment]] = [:]
    @Published private(set) var connectedProfileIds: Set<ProfileID> = []
    @Published private(set) var connectionIdsByProfile: [ProfileID: Set<ProfileID>] = [:]
    @Published private(set) var profileDistances: [ProfileID: Int] = [:]
    @Published private(set) var profileIntroducers: [ProfileID: Set<ProfileID>] = [:]
    @Published private(set) var postErrorMessage: String?

    private let syncEngine: SyncEngine
    private let makeRepositories: () throws -> ApplicationRepositories
    private let clock: ApplicationClock
    private var syncObservation: AnyCancellable?
#if DEBUG
    var loadFixtures: ((ApplicationRepositories, SignedEntityFactory) throws -> Void)?
#endif

    private var profileRepository: ProfileRepositoryProtocol?
    private var postRepository: PostRepositoryProtocol?
    private var profilePhotoRepository: ProfilePhotoRepositoryProtocol?
    private var interactionRepository: InteractionRepositoryProtocol?
    private var connectionRepository: ConnectionRepositoryProtocol?
    private let identityService: IdentityService
    private var entityFactory: SignedEntityFactory?
    private var syncDataService: SyncDataService?
    private var likeSequences: [UUID: UInt64] = [:]

    init(syncEngine: SyncEngine, identityService: IdentityService,
         clock: ApplicationClock,
         makeRepositories: @escaping () throws -> ApplicationRepositories) {
        self.syncEngine = syncEngine
        self.identityService = identityService
        self.clock = clock
        self.makeRepositories = makeRepositories
        syncObservation = syncEngine.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        syncEngine.didEstablishConnection = { [weak self] profile, localConnection, remoteConnection in
            self?.saveNearbyConnection(
                profile: profile,
                localConnection: localConnection,
                remoteConnection: remoteConnection
            )
        }
        syncEngine.isExistingConnection = { [weak self] profileId in
            self?.isConnected(to: profileId) == true
        }
        syncEngine.makeSyncInventory = { [weak self] scope in self?.makeNearbySyncInventory(scope) }
        syncEngine.makeSyncGraph = { [weak self] inventory in
            self?.makeNearbySyncGraph(missingFrom: inventory)
        }
        syncEngine.didReceiveSyncGraph = { [weak self] graph in
            self?.receiveNearbySyncGraph(graph) == true
        }
        syncEngine.makeSyncBundle = { [weak self] profileId, inventory in
            self?.makeNearbySyncBundle(for: profileId, missingFrom: inventory)
        }
        syncEngine.didReceiveSyncBundle = { [weak self] bundle in
            self?.receiveNearbySyncBundle(bundle) == true
        }
        bootstrapStorage()
    }

    var nearbyPeers: [NearbyPeer] { syncEngine.peers }
    var incomingNearbyRequest: IncomingNearbyRequest? { syncEngine.incomingRequest }
    var nearbyErrorMessage: String? { syncEngine.errorMessage }

    func lastSyncDate(for profileId: ProfileID) -> Date? {
        syncEngine.lastSyncDate(for: profileId)
    }

    func requestSync() { syncEngine.requestSync(.manual) }

    var currentProfile: Profile? {
        guard case .ready(let profile) = profileState else { return nil }
        return profile
    }

    func isConnected(to profileId: ProfileID) -> Bool {
        connectedProfileIds.contains(profileId)
    }

    func connections(for profileId: ProfileID) -> [Profile] {
        connectionIdsByProfile[profileId, default: []]
            .compactMap { profiles[$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func canViewPosts(from profile: Profile) -> Bool {
        ContentVisibility.canViewPosts(from: profile, viewerId: currentProfile?.id,
                                       distances: profileDistances)
    }

    func introducers(for profileId: ProfileID) -> [Profile] {
        guard profileDistances[profileId].map({ $0 > 1 }) == true else { return [] }
        return profileIntroducers[profileId, default: []]
            .compactMap { profiles[$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func profilePhoto(for profileId: ProfileID) -> Data? {
        guard profileId == currentProfile?.id || profileDistances[profileId] != nil else { return nil }
        return profilePhotoData[profileId]
    }

    func requestNearbyConnection(to peer: NearbyPeer) {
        syncEngine.requestConnection(to: peer)
    }

    func respondToNearbyRequest(accept: Bool) {
        syncEngine.respondToIncomingRequest(accept: accept)
    }

    func saveProfile(username: String, name: String, bio: String, imageData: Data?,
                     postVisibility: PostVisibility = .friends) {
        guard let profileRepository else {
            profileState = .failed("The database is unavailable.")
            return
        }

        do {
            let imageData = try imageData.map { try ImagePolicy.prepare($0, frame: .profile) }
            let identity = try identityService.loadIdentity() ?? identityService.createIdentity()
            let factory = SignedEntityFactory(identity: identity)
            let profile = try factory.profile(
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                bio: bio.trimmingCharacters(in: .whitespacesAndNewlines),
                postVisibility: postVisibility
            )
            try profileRepository.saveCurrent(profile)
            if let imageData, let profilePhotoRepository {
                try profilePhotoRepository.save(try factory.profilePhoto(imageData: imageData),
                                                imageData: imageData)
            }
            entityFactory = factory
            profileState = .ready(profile)
            loadProfiles()
            loadProfilePhotos()
            loadPosts()
            syncEngine.start(profile: profile, factory: factory)
        } catch {
            profileState = .needsProfile(errorMessage: error.localizedDescription)
        }
    }

    func updatePostVisibility(_ visibility: PostVisibility) {
        guard let profileRepository, let entityFactory, let profile = currentProfile,
              profile.postVisibility != visibility else { return }
        do {
            let updated = try entityFactory.profile(
                username: profile.username, name: profile.name, bio: profile.bio,
                postVisibility: visibility, connectionCount: profile.connectionCount,
                revision: profile.revision + 1
            )
            try profileRepository.saveCurrent(updated)
            profileState = .ready(updated)
            profiles[updated.id] = updated
            syncEngine.updateCurrentProfile(updated)
            syncEngine.requestSync(.localDataChanged)
            loadPosts()
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func updateProfile(bio: String, newImageData: Data?) -> Bool {
        guard let profileRepository, let profile = currentProfile, let entityFactory else {
            postErrorMessage = "The profile or signing key is unavailable."
            return false
        }
        do {
            let newImageData = try newImageData.map { try ImagePolicy.prepare($0, frame: .profile) }
            let updated = try entityFactory.profile(
                username: profile.username,
                name: profile.name,
                bio: bio.trimmingCharacters(in: .whitespacesAndNewlines),
                postVisibility: profile.postVisibility,
                connectionCount: profile.connectionCount,
                revision: profile.revision + 1
            )
            try profileRepository.saveCurrent(updated)

            if let newImageData, let profilePhotoRepository {
                let currentRevision = try profilePhotoRepository.loadPhotos().first {
                    $0.profileId == profile.id
                }?.revision ?? 0
                let photo = try entityFactory.profilePhoto(
                    imageData: newImageData,
                    revision: currentRevision + 1
                )
                try profilePhotoRepository.save(photo, imageData: newImageData)
                profilePhotoData[profile.id] = newImageData
            }

            profileState = .ready(updated)
            profiles[updated.id] = updated
            postErrorMessage = nil
            syncEngine.updateCurrentProfile(updated)
            syncEngine.requestSync(.localDataChanged)
            loadPosts()
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    func retryLoading() {
        if profileRepository == nil {
            bootstrapStorage()
        } else {
            loadProfile()
        }
    }

    @discardableResult
    func savePost(description: String, imageData: [Data], posterId: ProfileID) -> Bool {
        guard let postRepository, let entityFactory else {
            postErrorMessage = "The database or signing key is unavailable."
            return false
        }

        do {
            let imageData = try imageData.map { try ImagePolicy.prepare($0, frame: .post) }
            let post = try entityFactory.post(
                description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                imageData: imageData, createdAt: clock.now
            )
            guard post.posterId == posterId else { throw IdentityError.missingPrivateKey }
            do {
                for (image, data) in zip(post.images, imageData) {
                    try postRepository.saveImage(data, for: image)
                }
                try postRepository.save(post)
            } catch {
                try? postRepository.removeUnusedImages()
                throw error
            }
            for (image, data) in zip(post.images, imageData) { postImages[image.hash] = data }
            posts.insert(post, at: 0)
            postErrorMessage = nil
            syncEngine.requestSync(.localDataChanged)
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

        guard posts.contains(where: { $0.id == postId }) else { return }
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
            syncEngine.requestSync(.localDataChanged)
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

        guard posts.contains(where: { $0.id == postId }) else { return false }
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else { return false }

        do {
            let comment = try entityFactory.comment(postId: postId, body: trimmedBody, createdAt: clock.now)
            guard comment.authorId == authorId else { throw IdentityError.missingPrivateKey }
            try interactionRepository.addComment(comment)
            commentsByPost[postId, default: []].append(comment)
            postErrorMessage = nil
            syncEngine.requestSync(.localDataChanged)
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    func deletePost(_ post: Post) {
        guard post.posterId == currentProfile?.id,
              let interactionRepository, let postRepository, let entityFactory else { return }
        do {
            try interactionRepository.applyDeletion(
                try entityFactory.deletion(for: post, deletedAt: clock.now)
            )
            posts.removeAll { $0.id == post.id }
            let used = Set(posts.flatMap { $0.images.map(\.hash) })
            postImages = postImages.filter { used.contains($0.key) }
            commentsByPost.removeValue(forKey: post.id)
            likeCounts.removeValue(forKey: post.id)
            likedPostIds.remove(post.id)
            likeSequences.removeValue(forKey: post.id)
            postErrorMessage = nil
            syncEngine.requestSync(.localDataChanged)
            try postRepository.removeUnusedImages()
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

    func deleteComment(_ comment: Comment, currentProfileId: ProfileID) {
        guard comment.authorId == currentProfileId, currentProfileId == currentProfile?.id,
              let interactionRepository, let entityFactory else { return }

        do {
            try interactionRepository.applyDeletion(try entityFactory.deletion(for: comment, deletedAt: clock.now))
            commentsByPost[comment.postId]?.removeAll { $0.id == comment.id }
            postErrorMessage = nil
            syncEngine.requestSync(.localDataChanged)
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

#if DEBUG
    // Test adapters use production actions and sync validation; no direct writes.
    func exportTestBundle(for recipientId: ProfileID,
                          inventory: NearbySyncInventory) throws -> NearbySyncBundle {
        guard let syncDataService else { throw IdentityError.missingPrivateKey }
        return try syncDataService.makeBundle(for: recipientId, missingFrom: inventory)
    }

    func importTestBundle(_ bundle: NearbySyncBundle) -> Bool {
        receiveNearbySyncBundle(bundle)
    }

    func testInventory() throws -> NearbySyncInventory {
        guard let syncDataService else { throw IdentityError.missingPrivateKey }
        return try syncDataService.makeInventory(.local)
    }

    struct TestStorageSnapshot: Encodable {
        let posts: [Post]
        let comments: [Comment]
        let likes: [Like]
        let deletions: [DeletionTombstone]
        let validDeletionSignatures: Bool
    }

    func testStorageSnapshot() throws -> TestStorageSnapshot {
        guard let postRepository, let interactionRepository else { throw IdentityError.missingPrivateKey }
        let deletions = try interactionRepository.loadDeletions()
        return TestStorageSnapshot(
            posts: try postRepository.loadPosts(), comments: try interactionRepository.loadComments(),
            likes: try interactionRepository.loadLikes(), deletions: deletions,
            validDeletionSignatures: deletions.allSatisfy {
                guard let author = profiles[$0.authorId] else { return false }
                return SignedEntityVerifier.verify($0, author: author)
            }
        )
    }
#endif

#if DEBUG
    func loadSampleData() {
        guard
            let profileRepository,
            let postRepository,
            let interactionRepository,
            let connectionRepository,
            let profilePhotoRepository,
            let entityFactory,
            case .ready = profileState
        else {
            postErrorMessage = "The database is unavailable."
            return
        }

        do {
            guard let loadFixtures else { return }
            try loadFixtures(ApplicationRepositories(
                profiles: profileRepository, posts: postRepository,
                photos: profilePhotoRepository, interactions: interactionRepository,
                connections: connectionRepository
            ), entityFactory)
            try refreshCurrentProfileConnectionCount()
            loadProfiles()
            loadPosts()
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }
#endif

    private func bootstrapStorage() {
        do {
            let repositories = try makeRepositories()
            profileRepository = repositories.profiles
            profilePhotoRepository = repositories.photos
            postRepository = repositories.posts
            interactionRepository = repositories.interactions
            connectionRepository = repositories.connections
            syncDataService = SyncDataService(repositories: repositories)
            loadProfile()
        } catch {
            profileRepository = nil
            profilePhotoRepository = nil
            postRepository = nil
            interactionRepository = nil
            connectionRepository = nil
            syncDataService = nil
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
                    throw ApplicationError.invalidCurrentProfile
                }
                guard let identity = try identityService.loadIdentity(),
                      identity.profileId == profile.id else {
                    throw IdentityError.missingPrivateKey
                }
                let factory = SignedEntityFactory(identity: identity)
                entityFactory = factory
                profileState = .ready(profile)
                loadProfiles()
                try refreshCurrentProfileConnectionCount()
                loadPosts()
                syncEngine.start(profile: currentProfile ?? profile, factory: factory)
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
            loadProfilePhotos()
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

    private func loadProfilePhotos() {
        guard let profilePhotoRepository else { return }
        do {
            var loaded: [ProfileID: Data] = [:]
            for photo in try profilePhotoRepository.loadPhotos() {
                guard let author = profiles[photo.profileId],
                      let data = try profilePhotoRepository.loadImage(profileId: photo.profileId),
                      SignedEntityVerifier.verify(photo, author: author, imageData: data)
                else { continue }
                loaded[photo.profileId] = data
            }
            profilePhotoData = loaded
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
            let connections = try connectionRepository.loadConnections()
            connectionIdsByProfile = Dictionary(uniqueKeysWithValues: profiles.keys.map { profileId in
                (profileId, ConnectionGraph.connections(
                    for: profileId, profiles: profiles, connections: connections
                ))
            })
            let reachability = ConnectionGraph.reachability(
                from: currentProfile.id, profiles: profiles, connections: connections
            )
            let distances = reachability.distances
            profileDistances = distances
            profileIntroducers = reachability.introducers
            connectedProfileIds = Set(distances.filter { $0.value == 1 }.map(\.key))
            let loadedPosts = try postRepository.loadPosts().filter { post in
                guard let author = profiles[post.posterId],
                      SignedEntityVerifier.verify(post, author: author) else { return false }
                return ContentVisibility.canViewPosts(from: author, viewerId: currentProfile.id,
                                                      distances: distances)
            }
            var loadedImages: [Data: Data] = [:]

            for post in loadedPosts {
                for image in post.images {
                    if let data = try postRepository.loadImage(image) { loadedImages[image.hash] = data }
                }
            }

            posts = loadedPosts
            postImages = loadedImages
            postErrorMessage = nil
            loadInteractions()
            try postRepository.removeUnusedImages()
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

    private func saveNearbyConnection(profile: Profile,
                                      localConnection: ProfileConnection,
                                      remoteConnection: ProfileConnection) {
        guard let profileRepository, let connectionRepository else {
            postErrorMessage = "The database is unavailable."
            return
        }

        do {
            if profiles[profile.id].map({ $0.revision < profile.revision }) ?? true {
                try profileRepository.save(profile)
            }
            try connectionRepository.save(localConnection)
            try connectionRepository.save(remoteConnection)
            try refreshCurrentProfileConnectionCount()
            loadProfiles()
            loadPosts()
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

    private func refreshCurrentProfileConnectionCount() throws {
        guard let profileRepository, let connectionRepository, let entityFactory,
              let profile = currentProfile else { return }
        let loadedProfiles = try profileRepository.loadProfiles()
        let profileMap = Dictionary(uniqueKeysWithValues: loadedProfiles.map { ($0.id, $0) })
        let count = ConnectionGraph.connections(
            for: profile.id,
            profiles: profileMap,
            connections: try connectionRepository.loadConnections()
        ).count
        guard count != profile.connectionCount else { return }
        let updated = try entityFactory.profile(
            username: profile.username,
            name: profile.name,
            bio: profile.bio,
            postVisibility: profile.postVisibility,
            connectionCount: count,
            revision: profile.revision + 1
        )
        try profileRepository.saveCurrent(updated)
        profileState = .ready(updated)
        profiles[updated.id] = updated
        syncEngine.updateCurrentProfile(updated)
    }

    private func makeNearbySyncInventory(_ scope: InventoryScope) -> NearbySyncInventory? {
        do {
            return try syncDataService?.makeInventory(scope)
        } catch {
            postErrorMessage = error.localizedDescription
            return nil
        }
    }

    private func makeNearbySyncGraph(missingFrom inventory: NearbySyncInventory) -> NearbySyncGraph? {
        do {
            return try syncDataService?.makeGraph(missingFrom: inventory)
        } catch {
            postErrorMessage = error.localizedDescription
            return nil
        }
    }

    private func receiveNearbySyncGraph(_ graph: NearbySyncGraph) -> Bool {
        guard let syncDataService else { return false }
        do {
            try syncDataService.applyGraph(graph, profiles: profiles)
            try refreshCurrentProfileConnectionCount()
            loadProfiles()
            loadPosts()
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    private func makeNearbySyncBundle(for recipientId: ProfileID,
                                      missingFrom inventory: NearbySyncInventory) -> NearbySyncBundle? {
        do {
            return try syncDataService?.makeBundle(for: recipientId, missingFrom: inventory)
        } catch {
            postErrorMessage = error.localizedDescription
            return nil
        }
    }

    private func receiveNearbySyncBundle(_ bundle: NearbySyncBundle) -> Bool {
        guard let syncDataService, let currentProfile else { return false }
        do {
            try syncDataService.applyBundle(bundle, profiles: profiles, currentProfile: currentProfile)
            loadProfiles()
            loadPosts()
            return true
        } catch {
            // Earlier entities (including deletions) may already have committed.
            loadProfiles()
            loadPosts()
            postErrorMessage = error.localizedDescription
            return false
        }
    }
}

private enum ApplicationError: LocalizedError {
    case invalidCurrentProfile

    var errorDescription: String? {
        "The saved profile signature is invalid."
    }
}
