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
    @Published private(set) var profiles: [ProfileID: Profile] = [:]
    // Swift arrays and dictionaries share their storage until a candidate changes.
    // Publishing one value keeps the cursor, visible cards and interactions together.
    private struct FeedWindow {
        var groups: [UUID: FeedGroup] = [:]
        var timeline: [FeedRow] = []
        var limits: [String: Int] = [:]
        var members: [String: [UUID]] = [:]
        var sort: FeedSort = .received
        var rows: [FeedRow] = []
        var posts: [Post] = []
        var capacity = 10
        var distances: [ProfileID: Int]?
        var hasNewPosts = false
        var generation = 0
        var postRevision = 0
        var mediaRevision = 0
        var detailID: UUID?
        var gridAuthor: ProfileID?
        var grid: [FeedRow] = []
        var likeCounts: [UUID: Int] = [:]
        var commentLikers: [UUID: Set<ProfileID>] = [:]
        var likedPostIds: Set<UUID> = []
        var commentsByPost: [UUID: [Comment]] = [:]
    }

    private enum FeedRequest: Equatable {
        case refresh, more(Bool), reset(FeedSort), detail(UUID?), expand(String, Int)
    }
    private struct FeedFailure {
        let id = UUID()
        let request: FeedRequest
        let message: String
    }
    @Published private var feedFailure: FeedFailure?
    var feedFailureID: UUID? { feedFailure?.id }
    var feedFailureMessage: String? { feedFailure?.message }
    var paginationFailed: Bool { feedFailure?.request == .more(true) }
    @Published private(set) var activity = ActivitySnapshot()

    func markActivitySeen(_ id: Int64) throws {
        guard id > activity.seen, let postRepository else { return }
        try postRepository.markActivitySeen(id)
        activity.seen = id
    }

    func closePostBatch() throws {
        if activity.latest > 0 { try postRepository?.closePostBatch(activity.latest) }
    }

    @Published private var window = FeedWindow()
    var feed: [FeedRow] { window.rows }
    var timeline: [FeedRow] { window.timeline }
    var groups: [UUID: FeedGroup] { window.groups }
    func expandBatch(_ id: String, limit: Int) { performFeedRequest(.expand(id, limit)) }
    var posts: [Post] { window.posts }
    var feedSort: FeedSort { window.sort }
    var hasNewPosts: Bool { window.hasNewPosts }
    var feedGeneration: Int { window.generation }
    var postRevision: Int { window.postRevision }
    var mediaRevision: Int { window.mediaRevision }
    var likeCounts: [UUID: Int] { window.likeCounts }
    var commentLikers: [UUID: Set<ProfileID>] { window.commentLikers }
    var likedPostIds: Set<UUID> { window.likedPostIds }
    var commentsByPost: [UUID: [Comment]] { window.commentsByPost }
    private(set) var lastCreated: Post?
    private var reading = false
    private let images: NSCache<NSData, NSData> = {
        let cache = NSCache<NSData, NSData>()
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 32
        return cache
    }()
    @Published private(set) var profilePhotoData: [ProfileID: Data] = [:]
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
        syncEngine.dataService = { [weak self] in self?.syncDataService }
        syncEngine.applyRecords = { [weak self] records, photoData, incoming in
            guard let self, let service = self.syncDataService, let current = self.currentProfile else {
                throw SyncError.invalidTransfer
            }
            defer {
                self.loadProfiles()
                self.loadPosts()
            }
            try service.applyRecords(records, photoData: photoData, profiles: self.profiles, current: current, incoming: incoming)
            try self.refreshCurrentProfileConnectionCount()
        }
        bootstrapStorage()
    }

    var recentPeers: [NearbyPeer] { Array(syncEngine.recentPeers.values) }
    var radioStatus: [RadioService: String] { syncEngine.radioStatus }
    var nearbyEvents: [String] { syncEngine.events }
    func refreshNearby() { syncEngine.refreshNearby() }
    func setNearbyVisible(_ visible: Bool) { syncEngine.setNearbyVisible(visible) }

    var nearbyPeers: [NearbyPeer] { syncEngine.peers }
    var incomingNearbyRequest: IncomingNearbyRequest? { syncEngine.incomingRequest }
    var transportError: String? { syncEngine.transportError }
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

    func introducers(for profileId: ProfileID) -> [Profile] {
        ConnectionGraph.Reachability(distances: profileDistances, introducers: profileIntroducers)
            .introducerProfiles(for: profileId, profiles: profiles)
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
                     postVisibility: PostVisibility = .newProfileDefault) {
        guard let profileRepository else {
            profileState = .failed("The database is unavailable.")
            return
        }

        do {
            guard TextLimit.username.accepts(username), TextLimit.name.accepts(name), TextLimit.bio.accepts(bio) else {
                profileState = .needsProfile(errorMessage: "Provide a username and name within the profile text limits.")
                return
            }
            try imageData.map { try ImagePolicy.requirePrepared($0, frame: .profile) }
            let identity = try identityService.loadIdentity() ?? identityService.createIdentity()
            let factory = SignedEntityFactory(identity: identity)
            let profile = try factory.profile(
                username: username.trimmedInput,
                name: name.trimmedInput,
                bio: bio.trimmedInput,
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
            guard TextLimit.bio.accepts(bio) else {
                postErrorMessage = "Bio is too long."
                return false
            }
            try newImageData.map { try ImagePolicy.requirePrepared($0, frame: .profile) }
            let updated = try entityFactory.profile(
                username: profile.username,
                name: profile.name,
                bio: bio.trimmedInput,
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
    func savePost(description: String, imageData: [Data], posterId: ProfileID, createdAt: Date? = nil) -> Bool {
        guard let postRepository, let entityFactory, let currentProfile else {
            postErrorMessage = "The database or signing key is unavailable."
            return false
        }

        do {
            guard TextLimit.description.accepts(description) else {
                postErrorMessage = "Description is too long."
                return false
            }
            try imageData.forEach { try ImagePolicy.requirePrepared($0, frame: .post) }
            let post = try entityFactory.post(
                description: description.trimmedInput,
                imageData: imageData, postVisibility: currentProfile.postVisibility, createdAt: createdAt ?? clock.now
            )
            guard post.posterId == posterId else { throw IdentityError.missingPrivateKey }
            do {
                for (image, data) in zip(post.images, imageData) {
                    try postRepository.saveImage(data, for: image)
                }
                try postRepository.save(post, receivedAt: post.createdAt, batch: nil)
            } catch {
                try? postRepository.removeUnusedImages()
                throw error
            }
            // The post is durable. Only the feed refresh can still need a retry.
            lastCreated = post
            postErrorMessage = nil
            syncEngine.requestSync(.localDataChanged)
            do {
                try reconcile()
                completeFeedRequest(.refresh)
            } catch {
                feedFailure = FeedFailure(request: .refresh, message: error.localizedDescription)
            }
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

    @discardableResult
    func toggleLike(postId: UUID, profileId: ProfileID, commentId: UUID? = nil) -> Bool {
        guard let interactionRepository, let entityFactory else {
            postErrorMessage = "The database or signing key is unavailable."
            return false
        }

        guard visiblePost(postId) != nil else { return false }
        do {
            // A comment can exist in memory even when this post's likes were never loaded.
            if let commentId, try interactionRepository.comment(commentId)?.postId != postId { return false }
            let likes = try interactionRepository.loadLikes(postId: postId).filter { $0.commentId == commentId }
            let previous = likes.first { $0.profileId == profileId }
            let shouldLike = previous?.isLiked != true
            let like = try entityFactory.like(
                postId: postId, isLiked: shouldLike, sequence: (previous?.sequence ?? 0) + 1, commentId: commentId
            )
            guard like.profileId == profileId else { throw IdentityError.missingPrivateKey }
            try interactionRepository.save(like)
            if let commentId {
                var next = window
                var likers = Set(likes.filter(\.isLiked).map(\.profileId))
                if shouldLike { likers.insert(profileId) } else { likers.remove(profileId) }
                next.commentLikers[commentId] = likers
                window = next
            } else if posts.contains(where: { $0.id == postId }) || window.detailID == postId {
                var next = window
                next.likeCounts[postId] = likes.filter { $0.profileId != profileId && $0.isLiked }.count + (shouldLike ? 1 : 0)
                if shouldLike { next.likedPostIds.insert(postId) } else { next.likedPostIds.remove(postId) }
                window = next
            }
            postErrorMessage = nil
            syncEngine.requestSync(.localDataChanged)
            return shouldLike
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func addComment(to postId: UUID, body: String, authorId: ProfileID) -> Bool {
        guard let interactionRepository, let entityFactory else {
            postErrorMessage = "The database or signing key is unavailable."
            return false
        }

        guard visiblePost(postId) != nil else { return false }
        let trimmedBody = body.trimmedInput
        guard TextLimit.comment.acceptsSigned(trimmedBody) else { return false }

        do {
            let comment = try entityFactory.comment(postId: postId, body: trimmedBody, createdAt: clock.now)
            guard comment.authorId == authorId else { throw IdentityError.missingPrivateKey }
            try interactionRepository.addComment(comment)
            window.commentsByPost[postId, default: []].append(comment)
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
              let interactionRepository, let entityFactory else { return }
        do {
            try interactionRepository.applyDeletion(
                try entityFactory.deletion(for: post, deletedAt: clock.now)
            )
            try reconcile()
            postErrorMessage = nil
            syncEngine.requestSync(.localDataChanged)
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }

    func deleteComment(_ comment: Comment, currentProfileId: ProfileID) {
        guard comment.authorId == currentProfileId, currentProfileId == currentProfile?.id,
              let interactionRepository, let entityFactory else { return }

        do {
            try interactionRepository.applyDeletion(try entityFactory.deletion(for: comment, deletedAt: clock.now))
            window.commentLikers[comment.id] = nil
            window.commentsByPost[comment.postId]?.removeAll { $0.id == comment.id }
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

    func testImage(_ image: PostImage) -> Data? {
        try? postRepository?.loadImage(image)
    }

    func testComment(_ id: UUID) throws -> Comment? {
        guard let comment = try interactionRepository?.comment(id),
              visiblePost(comment.postId) != nil else { return nil }
        return comment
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
            window = FeedWindow(sort: try repositories.posts.loadSort())
            feedFailure = nil
            reading = false
            images.removeAllObjects()
            syncDataService = SyncDataService(repositories: repositories, clock: clock)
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
                let cached = profilePhotoData[photo.profileId].flatMap {
                    PostImage(hash: photo.imageHash).matches($0) ? $0 : nil
                }
                guard let author = profiles[photo.profileId],
                      let data = try cached ?? profilePhotoRepository.loadImage(profileId: photo.profileId),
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
        guard postRepository != nil, let connectionRepository else {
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
            try reconcile()
            completeFeedRequest(.refresh)
            postErrorMessage = nil
        } catch {
            feedFailure = FeedFailure(request: .refresh, message: error.localizedDescription)
        }
    }

    private func visible(_ post: Post) -> Bool {
        guard let author = profiles[post.posterId] else { return false }
        return ContentVisibility.permits(post: post, distance: profileDistances[post.posterId])
            && SignedEntityVerifier.verify(post, author: author)
    }

    func visiblePost(_ id: UUID) -> Post? {
        guard let post = try? postRepository?.row(id)?.post, visible(post) else { return nil }
        return post
    }

    func image(_ image: PostImage) async -> Data? {
        if let data = images.object(forKey: image.hash as NSData) { return data as Data }
        guard let data = try? await postRepository?.loadDisplayImage(image), !Task.isCancelled else { return nil }
        images.setObject(data as NSData, forKey: image.hash as NSData, cost: data.count)
        return data
    }

    func profilePosts(_ id: ProfileID) -> [FeedRow] {
        if window.gridAuthor != id {
            do {
                var next = window
                next.grid = try page(.created, after: nil, count: .max, author: id)
                next.gridAuthor = id
                window = next
            } catch {
                postErrorMessage = error.localizedDescription
                return []
            }
        }
        return window.grid
    }

    func closeGrid(_ id: ProfileID) {
        if window.gridAuthor == id {
            var next = window
            next.gridAuthor = nil
            next.grid = []
            window = next
        }
    }

    // Rejected rows advance the physical cursor without consuming visible slots.
    private func page(_ sort: FeedSort, after: FeedRow?, count: Int, author: ProfileID? = nil, skipBatch: String? = nil) throws -> [FeedRow] {
        guard let postRepository else { return [] }
        var result: [FeedRow] = []
        var cursor = after
        while result.count < count {
            let limit = min(10, count - result.count)
            let rows = try postRepository.page(sort: sort, after: cursor, limit: limit, author: author, skipBatch: skipBatch)
            for row in rows where visible(row.post) { result.append(row) }
            if rows.count < limit { break }
            cursor = rows.last
        }
        return result
    }

    func trackReading(_ value: Bool) {
        if !value && hasNewPosts { showNewPosts() } else { reading = value }
    }

    func showNewPosts() { performFeedRequest(.reset(feedSort)) }

    func sortFeed(_ sort: FeedSort) {
        if sort != feedSort { performFeedRequest(.reset(sort)) }
    }

    func more(grouped: Bool = false) { performFeedRequest(.more(grouped)) }

    func showDetail(_ id: UUID?) { performFeedRequest(.detail(id)) }

    func retryFeed() {
        performFeedRequest(feedFailure?.request ?? .refresh)
    }

    func dismissFeedFailure() { feedFailure = nil }

    private func completeFeedRequest(_ request: FeedRequest) {
        guard let pending = feedFailure?.request else { return }
        switch (request, pending) {
        case (.expand, .expand), (.reset, .expand), (.reset, .more), (.reset, .reset), (.detail, .detail), (.refresh, .refresh), (.more, .more):
            feedFailure = nil
        default: break
        }
    }

    private func performFeedRequest(_ request: FeedRequest) {
        do {
            var next = window
            switch request {
            case .refresh:
                loadPosts()
                return
            case .expand(let id, let limit):
                next.limits[id] = limit > 3 ? limit : nil
            case .reset(let sort):
                next.limits = [:]
                next.rows = try page(sort, after: nil, count: 10)
                next.sort = sort
                next.capacity = 10
                next.hasNewPosts = false
                next.generation += 1
            case .more(let grouped):
                let skip = grouped && feedSort == .received ? feed.last?.batch?.id : nil
                let extra = try page(feedSort, after: feed.last, count: 10, skipBatch: skip)
                if !extra.isEmpty {
                    next.rows.append(contentsOf: extra)
                    next.capacity = next.rows.count
                }
            case .detail(let id):
                next.detailID = id
            }
            try publish(next)
            completeFeedRequest(request)
            postErrorMessage = nil
        } catch {
            feedFailure = FeedFailure(request: request, message: error.localizedDescription)
        }
    }

    private func newer(_ a: FeedRow, _ b: FeedRow) -> Bool {
        if a.time(feedSort) == b.time(feedSort) { return a.post.id.uuidString > b.post.id.uuidString }
        return a.time(feedSort) > b.time(feedSort)
    }

    private func merge(_ row: FeedRow, through tail: FeedRow, into next: inout FeedWindow) {
        guard !newer(tail, row) else { return }
        var low = 0, high = next.rows.count
        while low < high {
            let mid = (low + high) / 2
            if newer(next.rows[mid], row) { low = mid + 1 } else { high = mid }
        }
        if low < next.rows.count && next.rows[low].post.id == row.post.id { return }
        if reading {
            next.hasNewPosts = true
            return
        }
        next.rows.insert(row, at: low)
        if low == 0 { next.capacity = 10 }
        if next.rows.count > next.capacity { next.rows.removeLast(next.rows.count - next.capacity) }
    }

    private func reconcile() throws {
        guard let postRepository, let interactionRepository else { return }
        let previous = window.distances ?? [:]
        let changed = Set(previous.keys).union(profileDistances.keys).filter { previous[$0] != profileDistances[$0] }
        let deleted = interactionRepository.deletedPosts
        let structural = window.distances == nil || !deleted.isEmpty || !changed.isEmpty || !postRepository.inserted.isEmpty
        guard structural || !interactionRepository.changedInteractions.isEmpty ||
                mediaRevision != postRepository.mediaRevision else { return }
        activity = try postRepository.activity(distances: profileDistances)
        var next = window
        next.distances = profileDistances
        next.mediaRevision = postRepository.mediaRevision
        let tail = feed.last
        if let author = next.gridAuthor, changed.contains(author) {
            next.gridAuthor = nil
            next.grid = []
        }
        if !deleted.isEmpty { next.grid.removeAll { deleted.contains($0.post.id) } }
        if !deleted.isEmpty || !changed.isEmpty {
            next.rows.removeAll { deleted.contains($0.post.id) || (changed.contains($0.post.posterId) && !visible($0.post)) }
            // A grouped page may have skipped the remaining physical rows.
            // Replace the last removed anchor if the batch still has members.
            let remaining = Set(next.rows.compactMap { $0.batch?.id })
            for (batch, members) in window.members where !remaining.contains(batch) {
                for id in members where !deleted.contains(id) {
                    guard let row = try postRepository.row(id), visible(row.post) else { continue }
                    let index = next.rows.firstIndex { newer(row, $0) } ?? next.rows.count
                    next.rows.insert(row, at: index)
                    break
                }
            }
        }
        // Freeze the loaded prefix while reading. Older arrivals remain reachable
        // through the cursor. One flag covers every arrival above that cursor.
        if tail != nil || next.gridAuthor != nil {
            for id in postRepository.inserted {
                if next.hasNewPosts && next.gridAuthor == nil { break }
                guard let row = try postRepository.row(id), visible(row.post) else { continue }
                if let tail { merge(row, through: tail, into: &next) }
                if row.post.posterId == next.gridAuthor {
                    let index = next.grid.firstIndex {
                        $0.post.createdAt < row.post.createdAt ||
                            ($0.post.createdAt == row.post.createdAt && $0.post.id.uuidString <= id.uuidString)
                    } ?? next.grid.count
                    if index == next.grid.count || next.grid[index].post.id != id { next.grid.insert(row, at: index) }
                }
            }
        }
        if let tail, !reading {
            for author in changed {
                guard let distance = profileDistances[author], distance < (previous[author] ?? .max) else { continue }
                var cursor: FeedRow?
                while true {
                    let batch = try postRepository.page(sort: feedSort, after: cursor, limit: 10, author: author, skipBatch: nil)
                    for row in batch where visible(row.post) { merge(row, through: tail, into: &next) }
                    guard batch.count == 10, let last = batch.last, newer(last, tail) else { break }
                    if next.rows.count == next.capacity, let end = next.rows.last, !newer(last, end) { break }
                    cursor = last
                }
            }
        }
        if next.rows.count < next.capacity && (tail == nil || structural) {
            let extra = try page(feedSort, after: next.rows.last, count: next.capacity - next.rows.count)
            next.rows.append(contentsOf: extra)
        }
        if reading && (!changed.isEmpty || (next.hasNewPosts && !deleted.isEmpty)) {
            next.hasNewPosts = try hasDeferredRows(next.rows)
        }
        if next.rows.isEmpty { next.hasNewPosts = false }
        if structural { next.postRevision += 1 }
        if !deleted.isEmpty { try postRepository.removeUnusedImages() }
        try publish(next)
        postRepository.inserted.removeAll()
        interactionRepository.deletedPosts.removeAll()
    }

    // A deletion or access change may remove the final deferred post. Stop
    // at the first difference, keeping at most one comparison page in memory.
    private func hasDeferredRows(_ feed: [FeedRow]) throws -> Bool {
        var offset = 0
        while offset < feed.count {
            let cursor = offset == 0 ? nil : feed[offset - 1]
            let batch = try page(feedSort, after: cursor, count: min(10, feed.count - offset))
            if batch.isEmpty { break }
            for row in batch {
                if row.post.id != feed[offset].post.id { return true }
                offset += 1
            }
        }
        return false
    }

    private func publish(_ candidate: FeedWindow) throws {
        guard let interactionRepository, let postRepository else { throw ApplicationError.invalidCurrentProfile }
        var next = candidate
        if !posts.lazy.map(\.id).elementsEqual(next.rows.lazy.map { $0.post.id }) {
            next.posts = next.rows.map(\.post)
        }
        // A physical page may end midway through a batch. Fetch only member
        // IDs for counts, then hydrate the preview or requested expansion page.
        var cached = Dictionary(uniqueKeysWithValues: window.timeline.map { ($0.post.id, $0) })
        for row in next.rows { cached[row.post.id] = row }
        next.groups = [:]
        next.timeline = []
        next.members = [:]
        for row in next.rows {
            guard next.sort == .received, let batch = row.batch else {
                next.timeline.append(row)
                continue
            }
            guard next.members[batch.id] == nil else { continue }
            let previous = next.generation == window.generation ? window.members[batch.id] : nil
            var members: [UUID]
            if let previous, next.postRevision == window.postRevision {
                members = previous
            } else {
                members = try postRepository.members(batch.id, distances: profileDistances)
            }
            // Defer additions to a visible group while reading, including
            // arrivals beyond the physical cursor. Always honor removals.
            if reading, let previous, previous != members {
                let known = Set(previous)
                let retained = members.filter { known.contains($0) }
                if !retained.isEmpty, retained.count < members.count {
                    next.hasNewPosts = true
                    members = retained
                }
            }
            next.members[batch.id] = members
            let limit = next.limits[batch.id] ?? 3
            var loaded: [FeedRow] = []
            for id in members.prefix(limit == 3 ? 6 : limit) {
                if let existing = cached[id] { loaded.append(existing) }
                else if let item = try postRepository.row(id), visible(item.post) { loaded.append(item) }
            }
            let shown = Array(loaded.prefix(limit))
            next.timeline += shown
            if members.count > 1 {
                let group = FeedGroup(batch: batch, count: members.count, rows: shown,
                                      thumbnails: loaded.dropFirst(limit).compactMap { $0.post.images.first },
                                      expanded: limit > 3 && members.count > 3)
                for item in shown { next.groups[item.post.id] = group }
            }
        }
        var ids = Set(next.posts.map(\.id))
        ids.formUnion(next.timeline.map { $0.post.id })
        if let id = next.detailID, let row = try postRepository.row(id), visible(row.post) { ids.insert(id) }
        for id in Set(commentsByPost.keys).subtracting(ids) {
            for comment in next.commentsByPost[id] ?? [] { next.commentLikers[comment.id] = nil }
            next.commentsByPost[id] = nil
            next.likeCounts[id] = nil
            next.likedPostIds.remove(id)
        }
        for id in ids where commentsByPost[id] == nil || interactionRepository.changedInteractions.contains(id) {
            for comment in next.commentsByPost[id] ?? [] { next.commentLikers[comment.id] = nil }
            let allLikes = try interactionRepository.loadLikes(postId: id)
            for like in allLikes where like.isLiked {
                if let target = like.commentId { next.commentLikers[target, default: []].insert(like.profileId) }
            }
            let likes = allLikes.filter { $0.commentId == nil }
            let mine = likes.first { $0.profileId == currentProfile?.id }
            next.likeCounts[id] = likes.filter(\.isLiked).count
            if mine?.isLiked == true { next.likedPostIds.insert(id) } else { next.likedPostIds.remove(id) }
            next.commentsByPost[id] = try interactionRepository.loadComments(postId: id)
        }
        // Persist the order only after all fallible reads have succeeded.
        if next.sort != feedSort { try postRepository.saveSort(next.sort) }
        if next.generation != feedGeneration || next.rows.isEmpty { reading = false }
        interactionRepository.changedInteractions.removeAll()
        window = next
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
