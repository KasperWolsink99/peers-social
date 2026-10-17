import Foundation

struct PostImage: Codable {
    let id: UUID
    let hash: Data
}

struct Post: Codable {
    static let maximumImages = 5
    let id: UUID
    let posterId: ProfileID
    let description: String
    let images: [PostImage]
    let createdAt: Date
    let formatVersion: Int
    let signature: Data
}

enum PostValidationError: LocalizedError {
    case invalidImageCount
    var errorDescription: String? { "Choose between one and five pictures." }
}
