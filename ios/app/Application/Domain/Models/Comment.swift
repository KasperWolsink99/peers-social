import Foundation

struct Comment: Identifiable, Codable {
    let id: UUID
    let postId: UUID
    let authorId: ProfileID
    let body: String
    let createdAt: Date
    let formatVersion: Int
    let signature: Data
}
