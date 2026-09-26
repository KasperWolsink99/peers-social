import Foundation
import SQLite

protocol InteractionRepositoryProtocol {
    func loadLikes() throws -> [Like]
    func setLiked(_ liked: Bool, postId: UUID, profileId: UUID) throws
    func loadComments() throws -> [Comment]
    func addComment(_ comment: Comment) throws
    func deleteComment(id: UUID, authorId: UUID) throws
}

final class InteractionRepository: InteractionRepositoryProtocol {
    private let database: Connection

    init(database: Connection) {
        self.database = database
    }

    func loadLikes() throws -> [Like] {
        try database.prepare(DatabaseSchema.Likes.table).map { row in
            guard
                let postId = UUID(uuidString: row[DatabaseSchema.Likes.postId]),
                let profileId = UUID(uuidString: row[DatabaseSchema.Likes.profileId])
            else {
                throw InteractionRepositoryError.invalidIdentifier
            }
            return Like(postId: postId, profileId: profileId)
        }
    }

    func setLiked(_ liked: Bool, postId: UUID, profileId: UUID) throws {
        let like = DatabaseSchema.Likes.table.filter(
            DatabaseSchema.Likes.postId == postId.uuidString &&
            DatabaseSchema.Likes.profileId == profileId.uuidString
        )

        if liked {
            try database.run(DatabaseSchema.Likes.table.insert(
                or: .ignore,
                DatabaseSchema.Likes.postId <- postId.uuidString,
                DatabaseSchema.Likes.profileId <- profileId.uuidString
            ))
        } else {
            try database.run(like.delete())
        }
    }

    func loadComments() throws -> [Comment] {
        try database.prepare(
            DatabaseSchema.Comments.table.order(DatabaseSchema.Comments.createdAt.asc)
        ).map { row in
            guard
                let id = UUID(uuidString: row[DatabaseSchema.Comments.id]),
                let postId = UUID(uuidString: row[DatabaseSchema.Comments.postId]),
                let authorId = UUID(uuidString: row[DatabaseSchema.Comments.authorId])
            else {
                throw InteractionRepositoryError.invalidIdentifier
            }

            return Comment(
                id: id,
                postId: postId,
                authorId: authorId,
                body: row[DatabaseSchema.Comments.body],
                createdAt: Date(timeIntervalSince1970: row[DatabaseSchema.Comments.createdAt])
            )
        }
    }

    func addComment(_ comment: Comment) throws {
        try database.run(DatabaseSchema.Comments.table.insert(
            or: .replace,
            DatabaseSchema.Comments.id <- comment.id.uuidString,
            DatabaseSchema.Comments.postId <- comment.postId.uuidString,
            DatabaseSchema.Comments.authorId <- comment.authorId.uuidString,
            DatabaseSchema.Comments.body <- comment.body,
            DatabaseSchema.Comments.createdAt <- comment.createdAt.timeIntervalSince1970
        ))
    }

    func deleteComment(id: UUID, authorId: UUID) throws {
        let comment = DatabaseSchema.Comments.table.filter(
            DatabaseSchema.Comments.id == id.uuidString &&
            DatabaseSchema.Comments.authorId == authorId.uuidString
        )
        try database.run(comment.delete())
    }
}

enum InteractionRepositoryError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? {
        "A saved interaction has an invalid identifier."
    }
}
