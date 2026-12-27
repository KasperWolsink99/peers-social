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
        if let id = like.commentId { return "comment:\(id.uuidString):\(like.profileId)" }
        return "\(like.postId.uuidString):\(like.profileId)"
    }

    static func deletionKey(_ deletion: DeletionTombstone) -> String {
        "\(deletion.entityKind.rawValue):\(deletion.entityId.uuidString):\(deletion.authorId)"
    }
}

// Offers contain no bodies or image bytes. Indices always refer to the current page.
struct RecordInfo: Codable, Equatable {
    let kind: String
    let key: String
    let version: UInt64
    var author: String = ""
    var hashes: [Data] = []

    func missing(from local: NearbySyncInventory) -> Bool {
        switch kind {
        case "profile": return local.profiles[key].map { $0 < version } ?? true
        case "connection": return local.connections[key].map { $0 < version } ?? true
        case "deletion": return local.deletions[key].map { $0 < version } ?? true
        case "post":
            guard let id = UUID(uuidString: key), local.deletions["post:\(key):\(author)"] == nil else { return false }
            return !local.posts.contains(id) || hashes.contains { !local.images.contains($0) }
        case "photo": return local.profilePhotos[key].map { $0 < version } ?? true
        case "like": return local.likes[key].map { $0 < version } ?? true
        case "comment": return UUID(uuidString: key).map { !local.comments.contains($0) } ?? false
        default: return false
        }
    }
}

enum SyncRecord: Codable {
    case profile(Profile)
    case connection(ProfileConnection)
    case deletion(DeletionTombstone)
    case post(Post)
    case photo(ProfilePhoto)
    case like(Like)
    case comment(Comment)

    var info: RecordInfo {
        switch self {
        case let .profile(p): return RecordInfo(kind: "profile", key: p.id, version: p.revision)
        case let .connection(c):
            return RecordInfo(kind: "connection", key: NearbySyncInventory.connectionKey(c), version: c.sequence)
        case let .deletion(d):
            return RecordInfo(kind: "deletion", key: NearbySyncInventory.deletionKey(d), version: d.sequence)
        case let .post(p):
            return RecordInfo(kind: "post", key: p.id.uuidString, version: 0, author: p.posterId, hashes: p.images.map(\.hash))
        case let .photo(p): return RecordInfo(kind: "photo", key: p.profileId, version: p.revision, hashes: [p.imageHash])
        case let .like(l): return RecordInfo(kind: "like", key: NearbySyncInventory.likeKey(l), version: l.sequence)
        case let .comment(c): return RecordInfo(kind: "comment", key: c.id.uuidString, version: 0)
        }
    }
}
