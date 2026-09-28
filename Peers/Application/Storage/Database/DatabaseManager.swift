import Foundation
import SQLite

enum DatabaseSchema {
    enum Profiles {
        static let table = Table("profiles")
        static let id = SQLite.Expression<String>("id")
        static let username = SQLite.Expression<String>("username")
        static let name = SQLite.Expression<String>("name")
        static let bio = SQLite.Expression<String>("bio")
        static let postVisibility = SQLite.Expression<Int64>("postVisibility")
        static let connectionCount = SQLite.Expression<Int64>("connectionCount")
        static let publicKey = SQLite.Expression<Blob>("publicKey")
        static let revision = SQLite.Expression<Int64>("revision")
        static let formatVersion = SQLite.Expression<Int64>("formatVersion")
        static let signature = SQLite.Expression<Blob>("signature")
    }

    enum Posts {
        static let table = Table("posts")
        static let id = SQLite.Expression<String>("id")
        static let posterId = SQLite.Expression<String>("posterId")
        static let description = SQLite.Expression<String>("description")
        static let imageId = SQLite.Expression<String>("imageId")
        static let imageHash = SQLite.Expression<Blob>("imageHash")
        static let createdAt = SQLite.Expression<Double>("createdAt")
        static let formatVersion = SQLite.Expression<Int64>("formatVersion")
        static let signature = SQLite.Expression<Blob>("signature")
    }

    enum ProfilePhotos {
        static let table = Table("profilePhotos")
        static let profileId = SQLite.Expression<String>("profileId")
        static let imageHash = SQLite.Expression<Blob>("imageHash")
        static let revision = SQLite.Expression<Int64>("revision")
        static let formatVersion = SQLite.Expression<Int64>("formatVersion")
        static let signature = SQLite.Expression<Blob>("signature")
    }

    enum Likes {
        static let table = Table("likes")
        static let postId = SQLite.Expression<String>("postId")
        static let profileId = SQLite.Expression<String>("profileId")
        static let isLiked = SQLite.Expression<Bool>("isLiked")
        static let sequence = SQLite.Expression<Int64>("sequence")
        static let formatVersion = SQLite.Expression<Int64>("formatVersion")
        static let signature = SQLite.Expression<Blob>("signature")
    }

    enum Connections {
        static let table = Table("connections")
        static let profileId = SQLite.Expression<String>("profileId")
        static let connectedProfileId = SQLite.Expression<String>("connectedProfileId")
        static let isConnected = SQLite.Expression<Bool>("isConnected")
        static let sequence = SQLite.Expression<Int64>("sequence")
        static let formatVersion = SQLite.Expression<Int64>("formatVersion")
        static let signature = SQLite.Expression<Blob>("signature")
    }

    enum Comments {
        static let table = Table("comments")
        static let id = SQLite.Expression<String>("id")
        static let postId = SQLite.Expression<String>("postId")
        static let authorId = SQLite.Expression<String>("authorId")
        static let body = SQLite.Expression<String>("body")
        static let createdAt = SQLite.Expression<Double>("createdAt")
        static let formatVersion = SQLite.Expression<Int64>("formatVersion")
        static let signature = SQLite.Expression<Blob>("signature")
    }

    enum Deletions {
        static let deletedAt = SQLite.Expression<Double?>("deletedAt")
        static let table = Table("deletions")
        static let entityKind = SQLite.Expression<String>("entityKind")
        static let entityId = SQLite.Expression<String>("entityId")
        static let authorId = SQLite.Expression<String>("authorId")
        static let sequence = SQLite.Expression<Int64>("sequence")
        static let formatVersion = SQLite.Expression<Int64>("formatVersion")
        static let signature = SQLite.Expression<Blob>("signature")
    }

    enum AppState {
        static let table = Table("appState")
        static let key = SQLite.Expression<String>("key")
        static let value = SQLite.Expression<String>("value")
        static let currentProfileIdKey = "currentProfileId"
    }
}

final class DatabaseManager {
    private static let schemaVersion = 6
    let connection: Connection

    init(directory databaseDirectory: URL) throws {
        let fileManager = FileManager.default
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
        let version = try connection.scalar("PRAGMA user_version") as? Int64 ?? 0
        if version < 3 {
            try resetLegacySchema()
        }

        try connection.run(DatabaseSchema.Profiles.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Profiles.id, primaryKey: true)
            table.column(DatabaseSchema.Profiles.username)
            table.column(DatabaseSchema.Profiles.name)
            table.column(DatabaseSchema.Profiles.bio)
            table.column(DatabaseSchema.Profiles.postVisibility)
            table.column(DatabaseSchema.Profiles.connectionCount, defaultValue: 0)
            table.column(DatabaseSchema.Profiles.publicKey)
            table.column(DatabaseSchema.Profiles.revision)
            table.column(DatabaseSchema.Profiles.formatVersion)
            table.column(DatabaseSchema.Profiles.signature)
        })

        if version >= 3 && version < 5 {
            try connection.run(DatabaseSchema.Profiles.table.addColumn(
                DatabaseSchema.Profiles.connectionCount,
                defaultValue: 0
            ))
        }

        try connection.run(DatabaseSchema.Posts.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Posts.id, primaryKey: true)
            table.column(DatabaseSchema.Posts.posterId)
            table.column(DatabaseSchema.Posts.description)
            table.column(DatabaseSchema.Posts.imageId)
            table.column(DatabaseSchema.Posts.imageHash)
            table.column(DatabaseSchema.Posts.createdAt)
            table.column(DatabaseSchema.Posts.formatVersion)
            table.column(DatabaseSchema.Posts.signature)
        })

        try connection.run(DatabaseSchema.ProfilePhotos.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.ProfilePhotos.profileId, primaryKey: true)
            table.column(DatabaseSchema.ProfilePhotos.imageHash)
            table.column(DatabaseSchema.ProfilePhotos.revision)
            table.column(DatabaseSchema.ProfilePhotos.formatVersion)
            table.column(DatabaseSchema.ProfilePhotos.signature)
            table.foreignKey(DatabaseSchema.ProfilePhotos.profileId,
                             references: DatabaseSchema.Profiles.table,
                             DatabaseSchema.Profiles.id, delete: .cascade)
        })

        try connection.run(DatabaseSchema.Likes.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Likes.postId)
            table.column(DatabaseSchema.Likes.profileId)
            table.column(DatabaseSchema.Likes.isLiked)
            table.column(DatabaseSchema.Likes.sequence)
            table.column(DatabaseSchema.Likes.formatVersion)
            table.column(DatabaseSchema.Likes.signature)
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
            table.column(DatabaseSchema.Connections.isConnected)
            table.column(DatabaseSchema.Connections.sequence)
            table.column(DatabaseSchema.Connections.formatVersion)
            table.column(DatabaseSchema.Connections.signature)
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
            table.column(DatabaseSchema.Comments.formatVersion)
            table.column(DatabaseSchema.Comments.signature)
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

        // Rebuild only the tombstone table, preserving existing signatures.
        try connection.transaction {
            if version >= 3 && version < 6 {
                try connection.execute("ALTER TABLE deletions RENAME TO legacyDeletions")
            }
            try connection.execute("""
                CREATE TABLE IF NOT EXISTS deletions (
                    entityKind TEXT NOT NULL CHECK (entityKind IN ('post', 'comment')),
                    entityId TEXT NOT NULL,
                    authorId TEXT NOT NULL,
                    deletedAt REAL,
                    sequence INTEGER NOT NULL,
                    formatVersion INTEGER NOT NULL,
                    signature BLOB NOT NULL,
                    CHECK (formatVersion = 2 OR deletedAt IS NOT NULL),
                    PRIMARY KEY (entityKind, entityId, authorId)
                )
                """)
            if version >= 3 && version < 6 {
                try connection.execute("""
                    INSERT INTO deletions
                        (entityKind, entityId, authorId, sequence, formatVersion, signature)
                    SELECT entityKind, entityId, authorId, sequence, formatVersion, signature
                    FROM legacyDeletions
                    """)
                try connection.execute("DROP TABLE legacyDeletions")
            }
            try connection.execute("PRAGMA user_version = \(Self.schemaVersion)")
        }

        try connection.execute("CREATE INDEX IF NOT EXISTS likes_postId ON likes(postId)")
        try connection.execute("CREATE INDEX IF NOT EXISTS comments_postId ON comments(postId)")
        try connection.execute("CREATE INDEX IF NOT EXISTS connections_profileId ON connections(profileId)")

        try connection.run(DatabaseSchema.AppState.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.AppState.key, primaryKey: true)
            table.column(DatabaseSchema.AppState.value)
        })
        try connection.execute("PRAGMA user_version = \(Self.schemaVersion)")
    }

    private func resetLegacySchema() throws {
        try connection.transaction {
            try connection.execute("DROP TABLE IF EXISTS comments")
            try connection.execute("DROP TABLE IF EXISTS likes")
            try connection.execute("DROP TABLE IF EXISTS connections")
            try connection.execute("DROP TABLE IF EXISTS posts")
            try connection.execute("DROP TABLE IF EXISTS profilePhotos")
            try connection.execute("DROP TABLE IF EXISTS profiles")
            try connection.execute("DROP TABLE IF EXISTS deletions")
            try connection.execute("DROP TABLE IF EXISTS appState")
        }
    }
}
