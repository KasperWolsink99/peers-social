import Foundation

struct Like {
    let postId: UUID
    let profileId: ProfileID
    let isLiked: Bool
    let sequence: UInt64
    let formatVersion: Int
    let signature: Data
}
