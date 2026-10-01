import Foundation

struct NearbySyncGraph: Codable {
    let profiles: [Profile]
    let connections: [ProfileConnection]
}

struct NearbySyncImage: Codable {
    let id: UUID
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

/// A snapshot of locally stored entities. Versions describe mutable records;
/// image hashes are advertised separately so missing files can be repaired.
struct NearbySyncInventory: Codable, Equatable {
    var profiles: [ProfileID: UInt64] = [:]
    var connections: [String: UInt64] = [:]
    var posts: Set<UUID> = []
    var images: [UUID: Data] = [:]
    var profilePhotos: [ProfileID: UInt64] = [:]
    var likes: [String: UInt64] = [:]
    var comments: Set<UUID> = []
    var deletions: [String: UInt64] = [:]

    mutating func include(_ graph: NearbySyncGraph) {
        for profile in graph.profiles {
            profiles[profile.id] = max(profiles[profile.id] ?? 0, profile.revision)
        }
        for connection in graph.connections {
            let key = Self.connectionKey(connection)
            connections[key] = max(connections[key] ?? 0, connection.sequence)
        }
    }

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
