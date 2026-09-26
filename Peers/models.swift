import Foundation

typealias ProfileID = String

enum EntityFormat {
    static let currentVersion = 1
}

struct Profile {
    let id: ProfileID
    let publicKey: Data
    let username: String
    let name: String
    let bio: String
    let revision: UInt64
    let formatVersion: Int
    let signature: Data
}

struct Post {
    let id: UUID
    let posterId: ProfileID
    let description: String
    let imageId: UUID
    let imageHash: Data
    let createdAt: Date
    let formatVersion: Int
    let signature: Data
}

struct Like {
    let postId: UUID
    let profileId: ProfileID
    let isLiked: Bool
    let sequence: UInt64
    let formatVersion: Int
    let signature: Data
}

struct ProfileConnection {
    let profileId: ProfileID
    let connectedProfileId: ProfileID
    let isConnected: Bool
    let sequence: UInt64
    let formatVersion: Int
    let signature: Data
}

struct Comment: Identifiable {
    let id: UUID
    let postId: UUID
    let authorId: ProfileID
    let body: String
    let createdAt: Date
    let formatVersion: Int
    let signature: Data
}

enum DeletedEntityKind: String {
    case comment
}

struct DeletionTombstone {
    let entityKind: DeletedEntityKind
    let entityId: UUID
    let authorId: ProfileID
    let sequence: UInt64
    let formatVersion: Int
    let signature: Data
}
