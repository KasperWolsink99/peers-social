import Foundation

struct Like: Codable {
    let postId: UUID
    let profileId: ProfileID
    let isLiked: Bool
    let sequence: UInt64
    let formatVersion: Int
    let signature: Data
    var commentId: UUID? = nil
}
