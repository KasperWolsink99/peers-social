import Foundation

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
