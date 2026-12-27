import Foundation
import SQLite

final class InteractionRepository: InteractionRepositoryProtocol {
    private let database: Connection
#if DEBUG
    var beforeFeedCommentRead: (() throws -> Void)?
#endif

    init(database: Connection) {
        self.database = database
    }

    var deletedPosts = Set<UUID>()
    var changedInteractions = Set<UUID>()

    func loadLikes(postId: UUID?) throws -> [Like] {
        try readLikes(DatabaseSchema.Likes.table, postId: postId, comments: false)
            + readLikes(Table("comment_likes"), postId: postId, comments: true)
    }

    private func readLikes(_ table: Table, postId: UUID?, comments: Bool) throws -> [Like] {
        var query = table
        if let postId { query = query.filter(DatabaseSchema.Likes.postId == postId.uuidString) }
        return try database.prepare(query).map { row in
            guard
                let postId = UUID(uuidString: row[DatabaseSchema.Likes.postId])
            else {
                throw InteractionRepositoryError.invalidIdentifier
            }
            var commentId: UUID?
            if comments {
                guard let id = UUID(uuidString: row[SQLite.Expression<String>("commentId")]) else {
                    throw InteractionRepositoryError.invalidIdentifier
                }
                commentId = id
            }
            return Like(
                postId: postId,
                profileId: row[DatabaseSchema.Likes.profileId],
                isLiked: row[DatabaseSchema.Likes.isLiked],
                sequence: UInt64(row[DatabaseSchema.Likes.sequence]),
                formatVersion: Int(row[DatabaseSchema.Likes.formatVersion]),
                signature: Data(row[DatabaseSchema.Likes.signature].bytes),
                commentId: commentId
            )
        }
    }

    func save(_ like: Like) throws {
        guard let sequence = Int64(exactly: like.sequence) else {
            throw InteractionRepositoryError.invalidSequence
        }
        if let commentId = like.commentId {
            try database.run("""
                INSERT INTO comment_likes (commentId, postId, profileId, isLiked, sequence, formatVersion, signature)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(commentId, profileId) DO UPDATE SET
                    isLiked = excluded.isLiked, sequence = excluded.sequence,
                    formatVersion = excluded.formatVersion, signature = excluded.signature
                WHERE excluded.sequence > comment_likes.sequence
                """, commentId.uuidString, like.postId.uuidString, like.profileId, Int64(like.isLiked ? 1 : 0),
                sequence, Int64(like.formatVersion), Blob(bytes: [UInt8](like.signature)))
        } else {
            try database.run("""
                INSERT INTO likes (postId, profileId, isLiked, sequence, formatVersion, signature)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(postId, profileId) DO UPDATE SET
                    isLiked = excluded.isLiked, sequence = excluded.sequence,
                    formatVersion = excluded.formatVersion, signature = excluded.signature
                WHERE excluded.sequence > likes.sequence
                """, like.postId.uuidString, like.profileId, Int64(like.isLiked ? 1 : 0),
                sequence, Int64(like.formatVersion), Blob(bytes: [UInt8](like.signature)))
        }
        guard database.changes > 0 else { return }
        changedInteractions.insert(like.postId)
    }

    func comment(_ id: UUID) throws -> Comment? {
        try comments(DatabaseSchema.Comments.table.filter(DatabaseSchema.Comments.id == id.uuidString)).first
    }

    func loadComments(postId: UUID?) throws -> [Comment] {
#if DEBUG
        if postId != nil { try beforeFeedCommentRead?() }
#endif
        var query = DatabaseSchema.Comments.table
        if let postId { query = query.filter(DatabaseSchema.Comments.postId == postId.uuidString) }
        return try comments(query.order(DatabaseSchema.Comments.createdAt.asc))
    }

    private func comments(_ query: Table) throws -> [Comment] {
        try database.prepare(query).map { row in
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
            or: .abort,
            DatabaseSchema.Comments.id <- comment.id.uuidString,
            DatabaseSchema.Comments.postId <- comment.postId.uuidString,
            DatabaseSchema.Comments.authorId <- comment.authorId,
            DatabaseSchema.Comments.body <- comment.body,
            DatabaseSchema.Comments.createdAt <- comment.createdAt.timeIntervalSince1970,
            DatabaseSchema.Comments.formatVersion <- Int64(comment.formatVersion),
            DatabaseSchema.Comments.signature <- Blob(bytes: [UInt8](comment.signature))
        ))
        changedInteractions.insert(comment.postId)
    }

    func applyDeletion(_ tombstone: DeletionTombstone) throws {
        try database.transaction {
            try database.run(DatabaseSchema.Deletions.table.insert(
                or: .replace,
                DatabaseSchema.Deletions.entityKind <- tombstone.entityKind.rawValue,
                DatabaseSchema.Deletions.entityId <- tombstone.entityId.uuidString,
                DatabaseSchema.Deletions.authorId <- tombstone.authorId,
                DatabaseSchema.Deletions.deletedAt <- tombstone.deletedAt.timeIntervalSince1970,
                DatabaseSchema.Deletions.sequence <- Int64(tombstone.sequence),
                DatabaseSchema.Deletions.formatVersion <- Int64(tombstone.formatVersion),
                DatabaseSchema.Deletions.signature <- Blob(bytes: [UInt8](tombstone.signature))
            ))
            if tombstone.entityKind == .post {
                let count = try database.run(DatabaseSchema.Posts.table.filter(
                    DatabaseSchema.Posts.id == tombstone.entityId.uuidString &&
                    DatabaseSchema.Posts.posterId == tombstone.authorId
                ).delete())
                if count > 0 { deletedPosts.insert(tombstone.entityId) }
                return
            }
            let comment = DatabaseSchema.Comments.table.filter(
                DatabaseSchema.Comments.id == tombstone.entityId.uuidString &&
                DatabaseSchema.Comments.authorId == tombstone.authorId
            )
            if let row = try database.pluck(comment), let id = UUID(uuidString: row[DatabaseSchema.Comments.postId]) {
                changedInteractions.insert(id)
            }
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
                deletedAt: Date(timeIntervalSince1970: row[DatabaseSchema.Deletions.deletedAt]),
                sequence: UInt64(row[DatabaseSchema.Deletions.sequence]),
                formatVersion: Int(row[DatabaseSchema.Deletions.formatVersion]),
                signature: Data(row[DatabaseSchema.Deletions.signature].bytes)
            )
        }
    }
}

enum InteractionRepositoryError: LocalizedError {
    case invalidIdentifier
    case invalidSequence

    var errorDescription: String? {
        switch self {
        case .invalidIdentifier: return "A saved interaction has an invalid identifier."
        case .invalidSequence: return "The like sequence exceeds the storage limit."
        }
    }
}
