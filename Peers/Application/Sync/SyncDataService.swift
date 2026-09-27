import Foundation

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

    func makeGraph() throws -> NearbySyncGraph {
        return NearbySyncGraph(
            profiles: try profileRepository.loadProfiles().filter(SignedEntityVerifier.verify),
            connections: try connectionRepository.loadConnections()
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

    func makeBundle(for recipientId: ProfileID) throws -> NearbySyncBundle {
        let allProfiles = try profileRepository.loadProfiles()
        let profileMap = Dictionary(uniqueKeysWithValues: allProfiles.map { ($0.id, $0) })
        let distances = ConnectionGraph.distances(
            from: recipientId, profiles: profileMap,
            connections: try connectionRepository.loadConnections()
        )
        let eligiblePosts = try postRepository.loadPosts().filter { post in
            guard let author = profileMap[post.posterId], let distance = distances[post.posterId]
            else { return false }
            return ContentVisibility.permits(author: author, distance: distance)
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
                  ContentVisibility.permits(author: author, distance: distance),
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
    }
}
