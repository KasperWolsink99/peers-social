import Foundation
import CryptoKit

/// Prepares and applies sync data using the same repositories as local actions.
/// The protocol engine never accesses storage or presentation state directly.
final class SyncDataService {
    private let profileRepository: ProfileRepositoryProtocol
    private let postRepository: PostRepositoryProtocol
    private let profilePhotoRepository: ProfilePhotoRepositoryProtocol
    private let interactionRepository: InteractionRepositoryProtocol
    private let connectionRepository: ConnectionRepositoryProtocol

    init(repositories: ApplicationRepositories) {
        profileRepository = repositories.profiles
        postRepository = repositories.posts
        profilePhotoRepository = repositories.photos
        interactionRepository = repositories.interactions
        connectionRepository = repositories.connections
    }

    func makeInventory() throws -> NearbySyncInventory {
        var inventory = NearbySyncInventory()
        let profiles = try profileRepository.loadProfiles()
        let profileMap = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        for profile in profiles { inventory.profiles[profile.id] = profile.revision }
        for connection in try connectionRepository.loadConnections() {
            inventory.connections[NearbySyncInventory.connectionKey(connection)] = connection.sequence
        }
        for post in try postRepository.loadPosts() {
            inventory.posts.insert(post.id)
            if let author = profileMap[post.posterId], SignedEntityVerifier.verify(post, author: author) {
                for image in post.images {
                    if let data = try postRepository.loadImage(id: image.id),
                       Data(SHA256.hash(data: data)) == image.hash {
                        inventory.images[image.id] = image.hash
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

    func makeGraph(missingFrom inventory: NearbySyncInventory) throws -> NearbySyncGraph {
        return NearbySyncGraph(
            profiles: try profileRepository.loadProfiles().filter { profile in
                SignedEntityVerifier.verify(profile) &&
                (inventory.profiles[profile.id].map { $0 < profile.revision } ?? true)
            },
            connections: try connectionRepository.loadConnections().filter { connection in
                inventory.connections[NearbySyncInventory.connectionKey(connection)]
                    .map { $0 < connection.sequence } ?? true
            }
        )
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
            return ContentVisibility.permits(author: author, distance: distance)
        }
        let postIds = Set(eligiblePosts.map(\.id))
        let likes = try interactionRepository.loadLikes().filter { like in
            postIds.contains(like.postId) &&
            (inventory.likes[NearbySyncInventory.likeKey(like)].map { $0 < like.sequence } ?? true)
        }
        let comments = try interactionRepository.loadComments().filter {
            postIds.contains($0.postId) && !inventory.comments.contains($0.id)
        }
        let profileIds = Set(eligiblePosts.map(\.posterId) + likes.map(\.profileId) +
                             comments.map(\.authorId) + deletions.map(\.authorId))
        let bundledProfileIds = profileIds.union(distances.keys)
        var images: [NearbySyncImage] = []
        for post in eligiblePosts where SignedEntityVerifier.verify(post, author: profileMap[post.posterId]!) {
            for image in post.images where inventory.images[image.id] != image.hash {
                if let data = try postRepository.loadImage(id: image.id), Data(SHA256.hash(data: data)) == image.hash {
                    images.append(NearbySyncImage(id: image.id, data: data))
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
                bundledProfileIds.contains(profile.id) &&
                (inventory.profiles[profile.id].map { $0 < profile.revision } ?? true)
            },
            posts: eligiblePosts.filter {
                !inventory.posts.contains($0.id) || $0.images.contains { inventory.images[$0.id] != $0.hash }
            }, images: images, profilePhotos: profilePhotos,
            likes: likes, comments: comments,
            deletions: deletions
        )
    }

    func applyBundle(_ bundle: NearbySyncBundle, profiles: [ProfileID: Profile],
                     currentProfile: Profile) throws {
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
        let imageMap = bundle.images.reduce(into: [UUID: Data]()) { result, image in
            result[image.id] = image.data
        }
        let storedPosts = try postRepository.loadPosts()
        var savedPostIds = Set(storedPosts.map(\.id))
        var acceptedPostIds = Set(storedPosts.filter { post in
            guard let author = profileMap[post.posterId] else { return false }
            return ContentVisibility.permits(author: author, distance: distances[post.posterId])
        }.map(\.id))
        for post in bundle.posts {
            guard savedDeletions["post:\(post.id.uuidString):\(post.posterId)"] == nil,
                  let author = profileMap[post.posterId],
                  let distance = distances[post.posterId],
                  ContentVisibility.permits(author: author, distance: distance),
                  SignedEntityVerifier.verify(post, author: author)
            else { continue }
            var data: [UUID: Data] = [:]
            for image in post.images {
                data[image.id] = try imageMap[image.id] ?? postRepository.loadImage(id: image.id)
            }
            guard SignedEntityVerifier.verify(post, author: author, imageData: data),
                  data.values.allSatisfy({ ImagePolicy.accepts($0, frame: .post) }) else { continue }
            for image in post.images where imageMap[image.id] != nil {
                try postRepository.saveImage(data[image.id]!, id: image.id)
            }
            if savedPostIds.insert(post.id).inserted { try postRepository.save(post) }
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
        var savedCommentIds = Set(try interactionRepository.loadComments().map(\.id))
        for comment in bundle.comments where acceptedPostIds.contains(comment.postId) {
            guard !savedCommentIds.contains(comment.id),
                  savedDeletions["comment:\(comment.id.uuidString):\(comment.authorId)"] == nil,
                  let author = profileMap[comment.authorId],
                  SignedEntityVerifier.verify(comment, author: author) else { continue }
            try interactionRepository.addComment(comment)
            savedCommentIds.insert(comment.id)
        }
    }
}
