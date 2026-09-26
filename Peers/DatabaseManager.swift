import Foundation
import SQLite

enum DatabaseSchema {
    enum Profiles {
        static let table = Table("profiles")
        static let id = SQLite.Expression<String>("id")
        static let username = SQLite.Expression<String>("username")
        static let name = SQLite.Expression<String>("name")
        static let bio = SQLite.Expression<String>("bio")
    }

    enum Posts {
        static let table = Table("posts")
        static let id = SQLite.Expression<String>("id")
        static let posterId = SQLite.Expression<String>("posterId")
        static let description = SQLite.Expression<String>("description")
        static let imageId = SQLite.Expression<String>("imageId")
    }

    enum Likes {
        static let table = Table("likes")
        static let postId = SQLite.Expression<String>("postId")
        static let profileId = SQLite.Expression<String>("profileId")
    }

    enum Connections {
        static let table = Table("connections")
        static let profileId = SQLite.Expression<String>("profileId")
        static let connectedProfileId = SQLite.Expression<String>("connectedProfileId")
    }

    enum Comments {
        static let table = Table("comments")
        static let id = SQLite.Expression<String>("id")
        static let postId = SQLite.Expression<String>("postId")
        static let authorId = SQLite.Expression<String>("authorId")
        static let body = SQLite.Expression<String>("body")
        static let createdAt = SQLite.Expression<Double>("createdAt")
    }

    enum AppState {
        static let table = Table("appState")
        static let key = SQLite.Expression<String>("key")
        static let value = SQLite.Expression<String>("value")
        static let currentProfileIdKey = "currentProfileId"
    }
}

final class DatabaseManager {
    let connection: Connection

    init() throws {
        let fileManager = FileManager.default
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let databaseDirectory = applicationSupport.appendingPathComponent("Peers", isDirectory: true)
        try fileManager.createDirectory(
            at: databaseDirectory,
            withIntermediateDirectories: true
        )

        connection = try Connection(
            databaseDirectory.appendingPathComponent("peers.sqlite3").path
        )
        try connection.execute("PRAGMA foreign_keys = ON")
        try migrate()
    }

    private func migrate() throws {
        try connection.run(DatabaseSchema.Profiles.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Profiles.id, primaryKey: true)
            table.column(DatabaseSchema.Profiles.username)
            table.column(DatabaseSchema.Profiles.name)
            table.column(DatabaseSchema.Profiles.bio)
        })

        try connection.run(DatabaseSchema.Posts.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Posts.id, primaryKey: true)
            table.column(DatabaseSchema.Posts.posterId)
            table.column(DatabaseSchema.Posts.description)
            table.column(DatabaseSchema.Posts.imageId)
        })

        try connection.run(DatabaseSchema.Likes.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Likes.postId)
            table.column(DatabaseSchema.Likes.profileId)
            table.primaryKey(DatabaseSchema.Likes.postId, DatabaseSchema.Likes.profileId)
            table.foreignKey(
                DatabaseSchema.Likes.postId,
                references: DatabaseSchema.Posts.table,
                DatabaseSchema.Posts.id,
                delete: .cascade
            )
            table.foreignKey(
                DatabaseSchema.Likes.profileId,
                references: DatabaseSchema.Profiles.table,
                DatabaseSchema.Profiles.id,
                delete: .cascade
            )
        })

        try connection.run(DatabaseSchema.Connections.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Connections.profileId)
            table.column(DatabaseSchema.Connections.connectedProfileId)
            table.primaryKey(
                DatabaseSchema.Connections.profileId,
                DatabaseSchema.Connections.connectedProfileId
            )
            table.foreignKey(
                DatabaseSchema.Connections.profileId,
                references: DatabaseSchema.Profiles.table,
                DatabaseSchema.Profiles.id,
                delete: .cascade
            )
            table.foreignKey(
                DatabaseSchema.Connections.connectedProfileId,
                references: DatabaseSchema.Profiles.table,
                DatabaseSchema.Profiles.id,
                delete: .cascade
            )
        })

        try connection.run(DatabaseSchema.Comments.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Comments.id, primaryKey: true)
            table.column(DatabaseSchema.Comments.postId)
            table.column(DatabaseSchema.Comments.authorId)
            table.column(DatabaseSchema.Comments.body)
            table.column(DatabaseSchema.Comments.createdAt)
            table.foreignKey(
                DatabaseSchema.Comments.postId,
                references: DatabaseSchema.Posts.table,
                DatabaseSchema.Posts.id,
                delete: .cascade
            )
            table.foreignKey(
                DatabaseSchema.Comments.authorId,
                references: DatabaseSchema.Profiles.table,
                DatabaseSchema.Profiles.id,
                delete: .cascade
            )
        })

        try connection.execute("CREATE INDEX IF NOT EXISTS likes_postId ON likes(postId)")
        try connection.execute("CREATE INDEX IF NOT EXISTS comments_postId ON comments(postId)")
        try connection.execute("CREATE INDEX IF NOT EXISTS connections_profileId ON connections(profileId)")

        try connection.run(DatabaseSchema.AppState.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.AppState.key, primaryKey: true)
            table.column(DatabaseSchema.AppState.value)
        })
    }
}
