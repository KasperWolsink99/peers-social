import Foundation

struct Post: Codable {
    let id: UUID
    let posterId: ProfileID
    let description: String
    let imageId: UUID
    let imageHash: Data
    let createdAt: Date
    let formatVersion: Int
    let signature: Data
}
