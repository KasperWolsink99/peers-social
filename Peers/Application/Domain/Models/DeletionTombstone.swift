import Foundation

enum DeletedEntityKind: String, Codable {
    case post
    case comment
}

struct DeletionTombstone: Codable {
    static let currentFormatVersion = 3
    let entityKind: DeletedEntityKind
    let entityId: UUID
    let authorId: ProfileID
    // Nil only for legacy tombstones whose signatures predate timestamps.
    let deletedAt: Date?
    let sequence: UInt64
    let formatVersion: Int
    let signature: Data
}
