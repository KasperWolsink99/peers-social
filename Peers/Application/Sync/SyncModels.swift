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

