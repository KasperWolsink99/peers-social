import Foundation

enum DeletedEntityKind: String, Codable {
    case comment
}

struct DeletionTombstone: Codable {
    let entityKind: DeletedEntityKind
    let entityId: UUID
    let authorId: ProfileID
    let sequence: UInt64
    let formatVersion: Int
    let signature: Data
}
