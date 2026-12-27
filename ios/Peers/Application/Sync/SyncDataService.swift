import Foundation

final class IncomingBatch {
    let peer: ProfileID
    let started: Date
    var batch: SyncBatch?

    init(peer: ProfileID, started: Date) {
        self.peer = peer
        self.started = started
    }
}

/// Prepares and applies sync data using the same repositories as local actions.
/// The protocol engine never accesses storage or presentation state directly.
final class SyncDataService {
    private let profileRepository: ProfileRepositoryProtocol
    private let postRepository: PostRepositoryProtocol
    private let profilePhotoRepository: ProfilePhotoRepositoryProtocol
    private let interactionRepository: InteractionRepositoryProtocol
    private let connectionRepository: ConnectionRepositoryProtocol

    private let clock: ApplicationClock

    init(repositories: ApplicationRepositories, clock: ApplicationClock) {
        self.clock = clock
        profileRepository = repositories.profiles
        postRepository = repositories.posts
        profilePhotoRepository = repositories.photos
        interactionRepository = repositories.interactions
        connectionRepository = repositories.connections
    }

    func makeInventory(_ scope: InventoryScope) throws -> NearbySyncInventory {
        var inventory = NearbySyncInventory()
        let profiles = try profileRepository.loadProfiles()
        let profileMap = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        for profile in profiles { inventory.profiles[profile.id] = profile.revision }
        if scope != .content {
            for connection in try connectionRepository.loadConnections() {
                inventory.connections[NearbySyncInventory.connectionKey(connection)] = connection.sequence
            }
        }
        if scope == .graph { return inventory }
        for post in try postRepository.loadPosts() {
            inventory.posts.insert(post.id)
            if let author = profileMap[post.posterId], SignedEntityVerifier.verify(post, author: author) {
                for image in post.images {
                    if try postRepository.loadImage(image) != nil {
                        inventory.images.insert(image.hash)
                    }
                }
            }
        }
        for photo in try profilePhotoRepository.loadPhotos() {
            if let author = profileMap[photo.profileId],
               let data = try profilePhotoRepository.loadImage(profileId: photo.profileId),
               SignedEntityVerifier.verify(photo, author: author, imageData: data) {
                inventory.profilePhotos[photo.profileId] = photo.revision
            }
        }
        for like in try interactionRepository.loadLikes() {
            inventory.likes[NearbySyncInventory.likeKey(like)] = like.sequence
        }
        for comment in try interactionRepository.loadComments() {
            inventory.comments.insert(comment.id)
        }
        for deletion in try interactionRepository.loadDeletions() {
            inventory.deletions[NearbySyncInventory.deletionKey(deletion)] = deletion.sequence
            // Deleted comments must not be requested again from a stale peer.
            if deletion.entityKind == .comment { inventory.comments.insert(deletion.entityId) }
        }
        return inventory
    }

    func records(for recipient: ProfileID, graph: Bool, commentLikes: Bool = false) throws -> [SyncRecord] {
        let profiles = try profileRepository.loadProfiles()
        let connections = try connectionRepository.loadConnections()
        if graph {
            return profiles.filter { SignedEntityVerifier.verify($0) }.map(SyncRecord.profile)
                + connections.map(SyncRecord.connection)
        }
        let authors = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        let distances = ConnectionGraph.distances(from: recipient, profiles: authors, connections: connections)
        var records = try interactionRepository.loadDeletions().map(SyncRecord.deletion)
        var ids = Set<UUID>()
        for post in try postRepository.loadPosts() {
            guard let author = authors[post.posterId],
                  ContentVisibility.permits(post: post, distance: distances[author.id]),
                  SignedEntityVerifier.verify(post, author: author) else { continue }
            ids.insert(post.id)
            records.append(.post(post))
        }
        for photo in try profilePhotoRepository.loadPhotos() where distances[photo.profileId] != nil {
            records.append(.photo(photo))
        }
        var targets = Set<UUID>()
        for comment in try interactionRepository.loadComments() where ids.contains(comment.postId) && TextLimit.comment.acceptsSigned(comment.body) {
            records.append(.comment(comment))
            targets.insert(comment.id)
        }
        for like in try interactionRepository.loadLikes() where ids.contains(like.postId) {
            if let id = like.commentId, !commentLikes || !targets.contains(id) { continue }
            records.append(.like(like))
        }
        return records
    }

    // Only resolve media through a previously selected, eligible record.
    func media(_ record: SyncRecord, index: Int) throws -> Data? {
        switch record {
        case let .post(post): return try postRepository.loadImage(post.images[index])
        case let .photo(photo):
            guard let data = try profilePhotoRepository.loadImage(profileId: photo.profileId),
                  PostImage(hash: photo.imageHash).matches(data) else { return nil }
            return data
        default: throw SyncError.invalidTransfer
        }
    }

    func hasImage(_ image: PostImage) throws -> Bool {
        guard image.hash.count == 32 else { throw SyncError.invalidTransfer }
        return try postRepository.loadImage(image) != nil || postRepository.stagedImage(image) != nil
    }

    func validatePost(_ post: Post, viewer: ProfileID) throws {
        let authors = Dictionary(uniqueKeysWithValues: try profileRepository.loadProfiles().map { ($0.id, $0) })
        let distances = ConnectionGraph.distances(from: viewer, profiles: authors,
                                                   connections: try connectionRepository.loadConnections())
        guard let author = authors[post.posterId], SignedEntityVerifier.verify(post, author: author),
              ContentVisibility.permits(post: post, distance: distances[author.id])
        else { throw SyncError.invalidTransfer }
    }

    func stage(_ post: Post, index: Int, bytes: Data, incoming: IncomingBatch) throws {
        guard ImagePolicy.accepts(bytes, frame: .post) else { throw SyncError.invalidTransfer }
        try postRepository.stageImage(bytes, for: post.images[index])
        if incoming.batch == nil {
            incoming.batch = try postRepository.resumeBatch(peer: incoming.peer, now: incoming.started)
        }
        if let batch = incoming.batch { try postRepository.progressBatch(id: batch.id, now: clock.now) }
    }

    func finishBatch(_ peer: ProfileID) throws {
        try postRepository.finishBatch(peer: peer, now: clock.now)
    }

    func applyRecords(_ records: [SyncRecord], photoData: Data?, profiles: [ProfileID: Profile],
                      current: Profile, incoming: IncomingBatch) throws {
        if let batch = incoming.batch { try postRepository.progressBatch(id: batch.id, now: clock.now) }
        var people: [Profile] = [], edges: [ProfileConnection] = [], posts: [Post] = []
        var photos: [NearbySyncProfilePhoto] = [], likes: [Like] = [], comments: [Comment] = []
        var deletions: [DeletionTombstone] = []
        for record in records {
            switch record {
            case let .profile(p): people.append(p)
            case let .connection(c): edges.append(c)
            case let .deletion(d): deletions.append(d)
            case let .post(p): posts.append(p)
            case let .photo(p):
                guard let photoData, let author = profiles[p.profileId],
                      SignedEntityVerifier.verify(p, author: author, imageData: photoData),
                      ImagePolicy.accepts(photoData, frame: .profile) else { throw SyncError.invalidTransfer }
                photos.append(NearbySyncProfilePhoto(photo: p, data: photoData))
            case let .like(l): likes.append(l)
            case let .comment(c): comments.append(c)
            }
        }
        if !people.isEmpty || !edges.isEmpty {
            try applyGraph(NearbySyncGraph(profiles: people, connections: edges), profiles: profiles)
            return
        }
        let bundle = NearbySyncBundle(profiles: [], posts: posts, images: [], profilePhotos: photos,
                                      likes: likes, comments: comments, deletions: deletions)
        try applyBundle(bundle, profiles: profiles, currentProfile: current, useStaging: true, incoming: incoming)
    }

    func applyGraph(_ graph: NearbySyncGraph, profiles: [ProfileID: Profile]) throws {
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
    }

    func makeBundle(for recipientId: ProfileID, missingFrom inventory: NearbySyncInventory) throws -> NearbySyncBundle {
        let allProfiles = try profileRepository.loadProfiles()
        let profileMap = Dictionary(uniqueKeysWithValues: allProfiles.map { ($0.id, $0) })
        let distances = ConnectionGraph.distances(
            from: recipientId, profiles: profileMap,
            connections: try connectionRepository.loadConnections()
        )
        let deletions = try interactionRepository.loadDeletions().filter { deletion in
            inventory.deletions[NearbySyncInventory.deletionKey(deletion)]
                .map { $0 < deletion.sequence } ?? true
        }
        let eligiblePosts = try postRepository.loadPosts().filter { post in
            guard inventory.deletions["post:\(post.id.uuidString):\(post.posterId)"] == nil
            else { return false }
            guard let author = profileMap[post.posterId], let distance = distances[post.posterId]
            else { return false }
            return ContentVisibility.permits(post: post, distance: distance) && SignedEntityVerifier.verify(post, author: author)
        }
        let postIds = Set(eligiblePosts.map(\.id))
        let likes = try interactionRepository.loadLikes().filter { like in
            postIds.contains(like.postId) &&
            (inventory.likes[NearbySyncInventory.likeKey(like)].map { $0 < like.sequence } ?? true)
        }
        let comments = try interactionRepository.loadComments().filter {
            postIds.contains($0.postId) && !inventory.comments.contains($0.id) && TextLimit.comment.acceptsSigned($0.body)
        }
        let profileIds = Set(eligiblePosts.map(\.posterId) + likes.map(\.profileId) +
                             comments.map(\.authorId) + deletions.map(\.authorId))
        let bundledProfileIds = profileIds.union(distances.keys)
        var images: [NearbySyncImage] = []
        for post in eligiblePosts {
            for image in post.images where !inventory.images.contains(image.hash) {
                if let data = try postRepository.loadImage(image) {
                    images.append(NearbySyncImage(hash: image.hash, data: data))
                }
            }
        }
        var profilePhotos: [NearbySyncProfilePhoto] = []
        for photo in try profilePhotoRepository.loadPhotos()
            where distances[photo.profileId] != nil &&
                (inventory.profilePhotos[photo.profileId].map { $0 < photo.revision } ?? true) {
            guard let author = profileMap[photo.profileId],
                  let data = try profilePhotoRepository.loadImage(profileId: photo.profileId),
                  SignedEntityVerifier.verify(photo, author: author, imageData: data)
            else { continue }
            profilePhotos.append(NearbySyncProfilePhoto(photo: photo, data: data))
        }
        return NearbySyncBundle(
            profiles: allProfiles.filter { profile in
                bundledProfileIds.contains(profile.id) && SignedEntityVerifier.verify(profile) &&
                (inventory.profiles[profile.id].map { $0 < profile.revision } ?? true)
            },
            posts: eligiblePosts.filter {
                !inventory.posts.contains($0.id) || $0.images.contains { !inventory.images.contains($0.hash) }
            }, images: images, profilePhotos: profilePhotos,
            likes: likes, comments: comments,
            deletions: deletions
        )
    }

    func applyBundle(_ bundle: NearbySyncBundle, profiles: [ProfileID: Profile],
                     currentProfile: Profile, useStaging: Bool = false, incoming: IncomingBatch? = nil) throws {
        let session = incoming ?? IncomingBatch(peer: "import:" + UUID().uuidString, started: clock.now)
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
        var savedPhotos = Dictionary(uniqueKeysWithValues:
            try profilePhotoRepository.loadPhotos().map { ($0.profileId, $0) }
        )
        for item in bundle.profilePhotos {
            let photo = item.photo
            guard distances[photo.profileId] != nil,
                  let author = profileMap[photo.profileId],
                  SignedEntityVerifier.verify(photo, author: author, imageData: item.data),
                  ImagePolicy.accepts(item.data, frame: .profile)
            else { continue }
            if let saved = savedPhotos[photo.profileId] {
                guard saved.revision <= photo.revision else { continue }
                if saved.revision == photo.revision,
                   let data = try profilePhotoRepository.loadImage(profileId: photo.profileId),
                   SignedEntityVerifier.verify(saved, author: author, imageData: data) {
                    continue
                }
            }
            try profilePhotoRepository.save(photo, imageData: item.data)
            savedPhotos[photo.profileId] = photo
        }
        var savedDeletions = Dictionary(uniqueKeysWithValues:
            try interactionRepository.loadDeletions().map {
                (NearbySyncInventory.deletionKey($0), $0.sequence)
            }
        )
        for deletion in bundle.deletions {
            let key = NearbySyncInventory.deletionKey(deletion)
            guard savedDeletions[key].map({ $0 < deletion.sequence }) ?? true,
                  let author = profileMap[deletion.authorId],
                  SignedEntityVerifier.verify(deletion, author: author) else { continue }
            try interactionRepository.applyDeletion(deletion)
            savedDeletions[key] = deletion.sequence
        }
        let imageMap = bundle.images.reduce(into: [Data: Data]()) { result, image in
            result[image.hash] = image.data
        }
        let interactionIds = Set(bundle.likes.map(\.postId) + bundle.comments.map(\.postId))
        let storedPosts = try interactionIds.union(bundle.posts.map(\.id)).compactMap { try postRepository.row($0)?.post }
        var savedSignatures = Dictionary(uniqueKeysWithValues: storedPosts.map { ($0.id, $0.signature) })
        var acceptedPostIds = Set(storedPosts.filter { post in
            guard interactionIds.contains(post.id), let author = profileMap[post.posterId] else { return false }
            return ContentVisibility.permits(post: post, distance: distances[post.posterId]) &&
                SignedEntityVerifier.verify(post, author: author)
        }.map(\.id))
        for post in bundle.posts {
            // A repeated record may repair missing media, but cannot redefine a saved post.
            if let signature = savedSignatures[post.id], signature != post.signature { continue }
            guard savedDeletions["post:\(post.id.uuidString):\(post.posterId)"] == nil,
                  let author = profileMap[post.posterId],
                  let distance = distances[post.posterId],
                  ContentVisibility.permits(post: post, distance: distance),
                  SignedEntityVerifier.verify(post, author: author)
            else { continue }
            // Validate one file at a time, keeping incomplete galleries out of the feed.
            guard try post.images.allSatisfy({ image in
                guard let bytes = try imageMap[image.hash] ?? postRepository.loadImage(image)
                    ?? (useStaging ? postRepository.stagedImage(image) : nil) else { return false }
                return image.matches(bytes) && ImagePolicy.accepts(bytes, frame: .post)
            }) else { continue }
            for image in post.images {
                if let bytes = try imageMap[image.hash] ?? (useStaging ? postRepository.stagedImage(image) : nil) {
                    try postRepository.saveImage(bytes, for: image)
                }
            }
            if savedSignatures[post.id] == nil {
                let receipt = Date(timeIntervalSince1970: (clock.now.timeIntervalSince1970 * 1000).rounded() / 1000)
                let own = post.posterId == currentProfile.id
                if !own, session.batch == nil {
                    session.batch = try postRepository.resumeBatch(peer: session.peer, now: session.started)
                    if incoming == nil { try finishBatch(session.peer) }
                }
                try postRepository.save(post, receivedAt: own ? post.createdAt : receipt,
                                        batch: own ? nil : session.batch)
                savedSignatures[post.id] = post.signature
            }
            acceptedPostIds.insert(post.id)
        }
        for comment in bundle.comments where acceptedPostIds.contains(comment.postId) {
            guard try interactionRepository.comment(comment.id) == nil,
                  savedDeletions["comment:\(comment.id.uuidString):\(comment.authorId)"] == nil,
                  let author = profileMap[comment.authorId],
                  SignedEntityVerifier.verify(comment, author: author) else { continue }
            try interactionRepository.addComment(comment)
        }
        let existingLikes = try Set(bundle.likes.map(\.postId)).flatMap {
            try interactionRepository.loadLikes(postId: $0)
        }
        var savedLikes = Dictionary(
            uniqueKeysWithValues: existingLikes.map {
                (NearbySyncInventory.likeKey($0), $0)
            }
        )
        for like in bundle.likes where acceptedPostIds.contains(like.postId) {
            guard let author = profileMap[like.profileId],
                  SignedEntityVerifier.verify(like, author: author) else { continue }
            if let id = like.commentId, try interactionRepository.comment(id)?.postId != like.postId { continue }
            let key = NearbySyncInventory.likeKey(like)
            guard savedLikes[key].map({ $0.sequence < like.sequence }) ?? true else { continue }
            try interactionRepository.save(like)
            savedLikes[key] = like
        }
    }
}
