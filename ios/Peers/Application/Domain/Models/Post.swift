import CryptoKit
import Foundation

struct PostImage: Codable {
    let hash: Data

    var fileName: String { hash.map { String(format: "%02x", $0) }.joined() }
    func matches(_ data: Data) -> Bool { Data(SHA256.hash(data: data)) == hash }
}

struct Post: Codable {
    static let currentFormatVersion = 4
    static let maximumImages = 5
    let id: UUID
    let posterId: ProfileID
    let description: String
    let postVisibility: PostVisibility
    let images: [PostImage]
    let createdAt: Date
    let formatVersion: Int
    let signature: Data
}

enum PostValidationError: LocalizedError {
    case invalidImageCount
    var errorDescription: String? { "Choose between one and five pictures." }
}
