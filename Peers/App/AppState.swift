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
    @Published private(set) var profilePhotoData: [ProfileID: Data] = [:]
    @Published private(set) var likeCounts: [UUID: Int] = [:]
    @Published private(set) var likedPostIds: Set<UUID> = []
    @Published private(set) var commentsByPost: [UUID: [Comment]] = [:]
    @Published private(set) var connectedProfileIds: Set<ProfileID> = []
    @Published private(set) var connectionIdsByProfile: [ProfileID: Set<ProfileID>] = [:]
    @Published private(set) var profileDistances: [ProfileID: Int] = [:]
    @Published private(set) var profileIntroducers: [ProfileID: Set<ProfileID>] = [:]
    @Published private(set) var postErrorMessage: String?

    let nearbyService = NearbyService()

    private var profileRepository: ProfileRepositoryProtocol?
    private var postRepository: PostRepositoryProtocol?
    private var profilePhotoRepository: ProfilePhotoRepositoryProtocol?
    private var interactionRepository: InteractionRepositoryProtocol?
    private var connectionRepository: ConnectionRepositoryProtocol?
    private let identityService = IdentityService()
    private var entityFactory: SignedEntityFactory?
    private var likeSequences: [UUID: UInt64] = [:]

    init() {
        nearbyService.didEstablishConnection = { [weak self] profile, localConnection, remoteConnection in
            self?.saveNearbyConnection(
                profile: profile,
                localConnection: localConnection,
                remoteConnection: remoteConnection
            )
        }
        nearbyService.isExistingConnection = { [weak self] profileId in
            self?.isConnected(to: profileId) == true
        }
        nearbyService.makeSyncGraph = { [weak self] in self?.makeNearbySyncGraph() }
        nearbyService.didReceiveSyncGraph = { [weak self] graph in
            self?.receiveNearbySyncGraph(graph) == true
        }
        nearbyService.makeSyncBundle = { [weak self] profileId in
            self?.makeNearbySyncBundle(for: profileId)
        }
        nearbyService.didReceiveSyncBundle = { [weak self] bundle in
            self?.receiveNearbySyncBundle(bundle) == true
        }
        bootstrapDatabase()
    }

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
        profile.id == currentProfile?.id ||
        profileDistances[profile.id].map { $0 <= profile.postVisibility.rawValue } == true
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
        nearbyService.requestConnection(to: peer)
    }

    func respondToNearbyRequest(accept: Bool) {
        nearbyService.respondToIncomingRequest(accept: accept)
    }

    func saveProfile(username: String, name: String, bio: String, imageData: Data?,
                     postVisibility: PostVisibility = .friends) {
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
            nearbyService.start(profile: profile, factory: factory)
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
            nearbyService.start(profile: updated, factory: entityFactory)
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
            nearbyService.start(profile: updated, factory: entityFactory)
            loadPosts()
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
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
            nearbyService.syncConnectedPeers()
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
            nearbyService.syncConnectedPeers()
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
            nearbyService.syncConnectedPeers()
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
            nearbyService.syncConnectedPeers()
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
            let profilePhotoRepository,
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
                profilePhotoRepository: profilePhotoRepository,
                currentFactory: entityFactory
            )
            try refreshCurrentProfileConnectionCount()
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
            profilePhotoRepository = ProfilePhotoRepository(database: databaseManager.connection)
            postRepository = PostRepository(database: databaseManager.connection)
            interactionRepository = InteractionRepository(database: databaseManager.connection)
            connectionRepository = ConnectionRepository(database: databaseManager.connection)
            loadProfile()
        } catch {
            profileRepository = nil
            profilePhotoRepository = nil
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
                let factory = SignedEntityFactory(identity: identity)
                entityFactory = factory
                profileState = .ready(profile)
                loadProfiles()
                try refreshCurrentProfileConnectionCount()
                loadPosts()
                nearbyService.start(profile: currentProfile ?? profile, factory: factory)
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
                guard let author = profiles[post.posterId] else { return false }
                return post.posterId == currentProfile.id ||
                    distances[post.posterId].map { $0 <= author.postVisibility.rawValue } == true
            }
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
        nearbyService.updateCurrentProfile(updated)
    }

    private func makeNearbySyncGraph() -> NearbySyncGraph? {
        guard let profileRepository, let connectionRepository else { return nil }
        do {
            return NearbySyncGraph(
                profiles: try profileRepository.loadProfiles().filter(SignedEntityVerifier.verify),
                connections: try connectionRepository.loadConnections()
            )
        } catch {
            postErrorMessage = error.localizedDescription
            return nil
        }
    }

    private func receiveNearbySyncGraph(_ graph: NearbySyncGraph) -> Bool {
        guard let profileRepository, let connectionRepository else { return false }
        do {
            var verifiedProfiles = profiles
            for profile in graph.profiles where SignedEntityVerifier.verify(profile) {
                if verifiedProfiles[profile.id].map({ $0.revision < profile.revision }) ?? true {
                    try profileRepository.save(profile)
                    verifiedProfiles[profile.id] = profile
                }
            }
            var savedConnections = Dictionary(
                uniqueKeysWithValues: try connectionRepository.loadConnections().map {
                    ("\($0.profileId):\($0.connectedProfileId)", $0)
                }
            )
            for connection in graph.connections {
                guard let author = verifiedProfiles[connection.profileId],
                      SignedEntityVerifier.verify(connection, author: author) else { continue }
                let key = "\(connection.profileId):\(connection.connectedProfileId)"
                guard savedConnections[key].map({ $0.sequence < connection.sequence }) ?? true
                else { continue }
                try connectionRepository.save(connection)
                savedConnections[key] = connection
            }
            try refreshCurrentProfileConnectionCount()
            loadProfiles()
            loadPosts()
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    private func makeNearbySyncBundle(for recipientId: ProfileID) -> NearbySyncBundle? {
        guard let profileRepository, let profilePhotoRepository, let connectionRepository,
              let postRepository, let interactionRepository else { return nil }
        do {
            let allProfiles = try profileRepository.loadProfiles()
            let profileMap = Dictionary(uniqueKeysWithValues: allProfiles.map { ($0.id, $0) })
            let distances = ConnectionGraph.distances(
                from: recipientId, profiles: profileMap,
                connections: try connectionRepository.loadConnections()
            )
            let eligiblePosts = try postRepository.loadPosts().filter { post in
                guard let author = profileMap[post.posterId], let distance = distances[post.posterId]
                else { return false }
                return distance <= author.postVisibility.rawValue
            }
            let postIds = Set(eligiblePosts.map(\.id))
            let likes = try interactionRepository.loadLikes().filter { postIds.contains($0.postId) }
            let comments = try interactionRepository.loadComments().filter { postIds.contains($0.postId) }
            let profileIds = Set(eligiblePosts.map(\.posterId) + likes.map(\.profileId) +
                                 comments.map(\.authorId))
            let bundledProfileIds = profileIds.union(distances.keys)
            var images: [NearbySyncImage] = []
            for post in eligiblePosts {
                if let data = try postRepository.loadImage(id: post.imageId),
                   SignedEntityVerifier.verify(post, author: profileMap[post.posterId]!, imageData: data) {
                    images.append(NearbySyncImage(id: post.imageId, data: data))
                }
            }
            var profilePhotos: [NearbySyncProfilePhoto] = []
            for photo in try profilePhotoRepository.loadPhotos()
                where distances[photo.profileId] != nil {
                guard let author = profileMap[photo.profileId],
                      let data = try profilePhotoRepository.loadImage(profileId: photo.profileId),
                      SignedEntityVerifier.verify(photo, author: author, imageData: data)
                else { continue }
                profilePhotos.append(NearbySyncProfilePhoto(photo: photo, data: data))
            }
            return NearbySyncBundle(
                profiles: allProfiles.filter { bundledProfileIds.contains($0.id) },
                posts: eligiblePosts, images: images, profilePhotos: profilePhotos,
                likes: likes, comments: comments,
                deletions: try interactionRepository.loadDeletions()
            )
        } catch {
            postErrorMessage = error.localizedDescription
            return nil
        }
    }

    private func receiveNearbySyncBundle(_ bundle: NearbySyncBundle) -> Bool {
        guard let profileRepository, let profilePhotoRepository, let connectionRepository,
              let postRepository, let interactionRepository, let currentProfile else { return false }
        do {
            var profileMap = profiles
            for profile in bundle.profiles where SignedEntityVerifier.verify(profile) {
                if profileMap[profile.id].map({ $0.revision < profile.revision }) ?? true {
                    try profileRepository.save(profile)
                    profileMap[profile.id] = profile
                }
            }
            let distances = ConnectionGraph.distances(
                from: currentProfile.id, profiles: profileMap,
                connections: try connectionRepository.loadConnections()
            )
            let savedPhotos = Dictionary(uniqueKeysWithValues:
                try profilePhotoRepository.loadPhotos().map { ($0.profileId, $0) }
            )
            for item in bundle.profilePhotos {
                let photo = item.photo
                guard distances[photo.profileId] != nil,
                      let author = profileMap[photo.profileId],
                      SignedEntityVerifier.verify(photo, author: author, imageData: item.data),
                      savedPhotos[photo.profileId].map({ $0.revision < photo.revision }) ?? true
                else { continue }
                try profilePhotoRepository.save(photo, imageData: item.data)
            }
            let imageMap = bundle.images.reduce(into: [UUID: Data]()) { result, image in
                result[image.id] = image.data
            }
            var acceptedPostIds: Set<UUID> = []
            for post in bundle.posts {
                guard let author = profileMap[post.posterId],
                      let distance = distances[post.posterId],
                      distance <= author.postVisibility.rawValue,
                      let image = imageMap[post.imageId],
                      SignedEntityVerifier.verify(post, author: author, imageData: image)
                else { continue }
                try postRepository.saveImage(image, id: post.imageId)
                try postRepository.save(post)
                acceptedPostIds.insert(post.id)
            }
            var savedLikes = Dictionary(
                uniqueKeysWithValues: try interactionRepository.loadLikes().map {
                    ("\($0.postId.uuidString):\($0.profileId)", $0)
                }
            )
            for like in bundle.likes where acceptedPostIds.contains(like.postId) {
                guard let author = profileMap[like.profileId],
                      SignedEntityVerifier.verify(like, author: author) else { continue }
                let key = "\(like.postId.uuidString):\(like.profileId)"
                guard savedLikes[key].map({ $0.sequence < like.sequence }) ?? true else { continue }
                try interactionRepository.save(like)
                savedLikes[key] = like
            }
            for comment in bundle.comments where acceptedPostIds.contains(comment.postId) {
                guard let author = profileMap[comment.authorId],
                      SignedEntityVerifier.verify(comment, author: author) else { continue }
                try interactionRepository.addComment(comment)
            }
            for deletion in bundle.deletions {
                guard let author = profileMap[deletion.authorId],
                      SignedEntityVerifier.verify(deletion, author: author) else { continue }
                try interactionRepository.deleteComment(deletion)
            }
            loadProfiles()
            loadPosts()
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }
}

private enum AppStateError: LocalizedError {
    case invalidCurrentProfile

    var errorDescription: String? {
        "The saved profile signature is invalid."
    }
}
