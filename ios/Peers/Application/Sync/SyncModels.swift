import Foundation

struct NearbySyncGraph: Codable {
    let profiles: [Profile]
    let connections: [ProfileConnection]
}

struct NearbySyncImage: Codable {
    let hash: Data
    let data: Data
}

struct NearbySyncProfilePhoto: Codable {
    let photo: ProfilePhoto
    let data: Data
}

struct NearbySyncBundle: Codable {
    let profiles: [Profile]
    let posts: [Post]
    let images: [NearbySyncImage]
    let profilePhotos: [NearbySyncProfilePhoto]
    let likes: [Like]
    let comments: [Comment]
    let deletions: [DeletionTombstone]
}

enum InventoryScope: Equatable {
    case local, graph, content
}

/// A snapshot of locally stored entities. Versions describe mutable records;
/// image hashes are advertised separately so missing files can be repaired.
struct NearbySyncInventory: Codable, Equatable {
    var profiles: [ProfileID: UInt64] = [:]
    var connections: [String: UInt64] = [:]
    var posts: Set<UUID> = []
    var images: Set<Data> = []
    var profilePhotos: [ProfileID: UInt64] = [:]
    var likes: [String: UInt64] = [:]
    var comments: Set<UUID> = []
    var deletions: [String: UInt64] = [:]

    static func connectionKey(_ connection: ProfileConnection) -> String {
        "\(connection.profileId):\(connection.connectedProfileId)"
    }

    static func likeKey(_ like: Like) -> String {
        "\(like.postId.uuidString):\(like.profileId)"
    }

    static func deletionKey(_ deletion: DeletionTombstone) -> String {
        "\(deletion.entityKind.rawValue):\(deletion.entityId.uuidString):\(deletion.authorId)"
    }
}
