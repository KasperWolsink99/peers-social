import Foundation
import SQLite

final class InteractionRepository: InteractionRepositoryProtocol {
    private let database: Connection

    init(database: Connection) {
        self.database = database
    }

    func loadLikes() throws -> [Like] {
        try database.prepare(DatabaseSchema.Likes.table).map { row in
            guard
                let postId = UUID(uuidString: row[DatabaseSchema.Likes.postId])
            else {
                throw InteractionRepositoryError.invalidIdentifier
            }
            return Like(
                postId: postId,
                profileId: row[DatabaseSchema.Likes.profileId],
                isLiked: row[DatabaseSchema.Likes.isLiked],
                sequence: UInt64(row[DatabaseSchema.Likes.sequence]),
                formatVersion: Int(row[DatabaseSchema.Likes.formatVersion]),
                signature: Data(row[DatabaseSchema.Likes.signature].bytes)
            )
        }
    }

    func save(_ like: Like) throws {
        try database.run(DatabaseSchema.Likes.table.insert(
            or: .replace,
            DatabaseSchema.Likes.postId <- like.postId.uuidString,
            DatabaseSchema.Likes.profileId <- like.profileId,
            DatabaseSchema.Likes.isLiked <- like.isLiked,
            DatabaseSchema.Likes.sequence <- Int64(like.sequence),
            DatabaseSchema.Likes.formatVersion <- Int64(like.formatVersion),
            DatabaseSchema.Likes.signature <- Blob(bytes: [UInt8](like.signature))
        ))
    }

    func loadComments() throws -> [Comment] {
        try database.prepare(
            DatabaseSchema.Comments.table.order(DatabaseSchema.Comments.createdAt.asc)
        ).map { row in
            guard
                let id = UUID(uuidString: row[DatabaseSchema.Comments.id]),
                let postId = UUID(uuidString: row[DatabaseSchema.Comments.postId])
            else {
                throw InteractionRepositoryError.invalidIdentifier
            }

            return Comment(
                id: id,
                postId: postId,
                authorId: row[DatabaseSchema.Comments.authorId],
                body: row[DatabaseSchema.Comments.body],
                createdAt: Date(timeIntervalSince1970: row[DatabaseSchema.Comments.createdAt]),
                formatVersion: Int(row[DatabaseSchema.Comments.formatVersion]),
                signature: Data(row[DatabaseSchema.Comments.signature].bytes)
            )
        }
    }

    func addComment(_ comment: Comment) throws {
        try database.run(DatabaseSchema.Comments.table.insert(
            or: .replace,
            DatabaseSchema.Comments.id <- comment.id.uuidString,
            DatabaseSchema.Comments.postId <- comment.postId.uuidString,
            DatabaseSchema.Comments.authorId <- comment.authorId,
            DatabaseSchema.Comments.body <- comment.body,
            DatabaseSchema.Comments.createdAt <- comment.createdAt.timeIntervalSince1970,
            DatabaseSchema.Comments.formatVersion <- Int64(comment.formatVersion),
            DatabaseSchema.Comments.signature <- Blob(bytes: [UInt8](comment.signature))
        ))
    }

    func applyDeletion(_ tombstone: DeletionTombstone) throws {
        try database.transaction {
            try database.run(DatabaseSchema.Deletions.table.insert(
                or: .replace,
                DatabaseSchema.Deletions.entityKind <- tombstone.entityKind.rawValue,
                DatabaseSchema.Deletions.entityId <- tombstone.entityId.uuidString,
                DatabaseSchema.Deletions.authorId <- tombstone.authorId,
                DatabaseSchema.Deletions.deletedAt <- tombstone.deletedAt?.timeIntervalSince1970,
                DatabaseSchema.Deletions.sequence <- Int64(tombstone.sequence),
                DatabaseSchema.Deletions.formatVersion <- Int64(tombstone.formatVersion),
                DatabaseSchema.Deletions.signature <- Blob(bytes: [UInt8](tombstone.signature))
            ))
            if tombstone.entityKind == .post {
                try database.run(DatabaseSchema.Posts.table.filter(
                    DatabaseSchema.Posts.id == tombstone.entityId.uuidString &&
                    DatabaseSchema.Posts.posterId == tombstone.authorId
                ).delete())
                return
            }
            let comment = DatabaseSchema.Comments.table.filter(
                DatabaseSchema.Comments.id == tombstone.entityId.uuidString &&
                DatabaseSchema.Comments.authorId == tombstone.authorId
            )
            try database.run(comment.delete())
        }
    }

    func loadDeletions() throws -> [DeletionTombstone] {
        try database.prepare(DatabaseSchema.Deletions.table).map { row in
            guard let kind = DeletedEntityKind(rawValue: row[DatabaseSchema.Deletions.entityKind]),
                  let id = UUID(uuidString: row[DatabaseSchema.Deletions.entityId])
            else { throw InteractionRepositoryError.invalidIdentifier }
            return DeletionTombstone(
                entityKind: kind, entityId: id,
                authorId: row[DatabaseSchema.Deletions.authorId],
                deletedAt: row[DatabaseSchema.Deletions.deletedAt].map { Date(timeIntervalSince1970: $0) },
                sequence: UInt64(row[DatabaseSchema.Deletions.sequence]),
                formatVersion: Int(row[DatabaseSchema.Deletions.formatVersion]),
                signature: Data(row[DatabaseSchema.Deletions.signature].bytes)
            )
        }
    }
}

enum InteractionRepositoryError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? {
        "A saved interaction has an invalid identifier."
    }
}
