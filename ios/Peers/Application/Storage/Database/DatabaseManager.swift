import Foundation
import SQLite

// Keep the V1 declarations frozen. Introduce separate live mappings when they diverge.
typealias DatabaseSchema = BaselineSchema

enum BaselineSchema {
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
        static let postVisibility = SQLite.Expression<Int64>("postVisibility")
        static let images = SQLite.Expression<Blob>("images")
        static let receivedAt = SQLite.Expression<Double>("receivedAt")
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
        static let deletedAt = SQLite.Expression<Double>("deletedAt")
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
        try DatabaseMigrations.apply(to: connection)
    }
}

private enum DatabaseMigrations {
    // Position is the version, starting at 1. Append only.
    static let migrations: [(Connection) throws -> Void] = [baseline, feedIndexes, authorIndexes, activity, syncBatches, commentLikes]

    private static func commentLikes(_ db: Connection) throws {
        try db.execute("""
            CREATE TABLE comment_likes (
                commentId TEXT NOT NULL REFERENCES comments(id) ON DELETE CASCADE,
                postId TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
                profileId TEXT NOT NULL REFERENCES profiles(id), isLiked INTEGER NOT NULL,
                sequence INTEGER NOT NULL, formatVersion INTEGER NOT NULL, signature BLOB NOT NULL,
                PRIMARY KEY(commentId, profileId));
            CREATE INDEX comment_likes_post ON comment_likes(postId);
            """)
    }

    private static func syncBatches(_ db: Connection) throws {
        try db.execute("""
            CREATE TABLE sync_batches (id TEXT PRIMARY KEY NOT NULL, peer TEXT NOT NULL, started REAL NOT NULL, activity REAL NOT NULL, completed REAL);
            CREATE UNIQUE INDEX open_batch ON sync_batches(peer) WHERE completed IS NULL;
            CREATE TABLE sync_members (post TEXT PRIMARY KEY NOT NULL REFERENCES posts(id) ON DELETE CASCADE, batch TEXT NOT NULL REFERENCES sync_batches(id), receipt REAL NOT NULL);
            CREATE INDEX batch_members ON sync_members(batch);
            """)
    }

    static func apply(to connection: Connection) throws {
        try connection.transaction(.immediate) {
            guard let version = try connection.scalar("PRAGMA user_version") as? Int64,
                  (0...Int64(migrations.count)).contains(version) else {
                throw failure("Unsupported Peers database version")
            }
            for index in Int(version)..<migrations.count {
                try migrations[index](connection)
                try connection.execute("PRAGMA user_version = \(index + 1)")
            }
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Peers.Database", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // V4. Record receipts atomically with content. Existing rows intentionally stay quiet.
    private static func activity(_ connection: Connection) throws {
        try connection.execute("""
            CREATE TABLE activity_state (
                id INTEGER PRIMARY KEY CHECK(id = 1), seen INTEGER NOT NULL, feed_boundary INTEGER NOT NULL)
            """)
        try connection.execute("""
            INSERT INTO activity_state VALUES (1, 0, 0)
            """)
        try connection.execute("""
            CREATE TABLE activities (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL, actor TEXT NOT NULL,
                post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
                comment_id TEXT REFERENCES comments(id) ON DELETE CASCADE,
                batch INTEGER NOT NULL DEFAULT 0,
                received_ms INTEGER NOT NULL DEFAULT (CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)))
            """)
        try connection.execute("""
            CREATE INDEX activity_post ON activities(post_id, actor, kind)
            """)
        try connection.execute("""
            CREATE INDEX activity_comment ON activities(comment_id)
            """)
        try connection.execute("""
            CREATE TRIGGER activity_posts AFTER INSERT ON posts
            WHEN NEW.posterId != (SELECT value FROM appState WHERE key = 'currentProfileId')
            BEGIN
                INSERT INTO activities(kind, actor, post_id, batch)
                SELECT 'post', NEW.posterId, NEW.id, feed_boundary FROM activity_state;
            END
            """)
        try connection.execute("""
            CREATE TRIGGER activity_comments AFTER INSERT ON comments
            WHEN NEW.authorId != (SELECT value FROM appState WHERE key = 'currentProfileId')
                AND (SELECT posterId FROM posts WHERE id = NEW.postId) = (SELECT value FROM appState WHERE key = 'currentProfileId')
            BEGIN
                INSERT INTO activities(kind, actor, post_id, comment_id)
                VALUES ('comment', NEW.authorId, NEW.postId, NEW.id);
            END
            """)
        try connection.execute("""
            CREATE TRIGGER activity_like_insert AFTER INSERT ON likes
            WHEN NEW.profileId != (SELECT value FROM appState WHERE key = 'currentProfileId')
                AND (SELECT posterId FROM posts WHERE id = NEW.postId) = (SELECT value FROM appState WHERE key = 'currentProfileId')
            BEGIN
                DELETE FROM activities WHERE kind = 'like' AND post_id = NEW.postId AND actor = NEW.profileId;
                INSERT INTO activities(kind, actor, post_id)
                SELECT 'like', NEW.profileId, NEW.postId WHERE NEW.isLiked = 1;
            END
            """)
        try connection.execute("""
            CREATE TRIGGER activity_like_update AFTER UPDATE ON likes
            WHEN NEW.profileId != (SELECT value FROM appState WHERE key = 'currentProfileId')
                AND (SELECT posterId FROM posts WHERE id = NEW.postId) = (SELECT value FROM appState WHERE key = 'currentProfileId')
            BEGIN
                DELETE FROM activities WHERE kind = 'like' AND post_id = NEW.postId AND actor = NEW.profileId;
                INSERT INTO activities(kind, actor, post_id)
                SELECT 'like', NEW.profileId, NEW.postId WHERE NEW.isLiked = 1;
            END
            """)
    }

    private static func baseline(_ connection: Connection) throws {
        if let existing = try tableDefinitions(connection) {
            let reference = try Connection(.inMemory)
            try createBaseline(reference)
            guard existing == (try tableDefinitions(reference)) else {
                throw failure("Unrecognized unversioned Peers database")
            }
        }
        try createBaseline(connection)
    }

    private static func tableDefinitions(_ connection: Connection) throws -> String? {
        try connection.scalar("""
            SELECT group_concat(sql, char(10)) FROM (
                SELECT sql FROM sqlite_master WHERE type = 'table'
                AND name NOT GLOB 'sqlite_*' ORDER BY name
            )
            """) as? String
    }

    private static func createBaseline(_ connection: Connection) throws {
        try connection.run(BaselineSchema.Profiles.table.create(ifNotExists: true) { table in
            table.column(BaselineSchema.Profiles.id, primaryKey: true)
            table.column(BaselineSchema.Profiles.username)
            table.column(BaselineSchema.Profiles.name)
            table.column(BaselineSchema.Profiles.bio)
            table.column(BaselineSchema.Profiles.postVisibility)
            table.column(BaselineSchema.Profiles.connectionCount, defaultValue: 0)
            table.column(BaselineSchema.Profiles.publicKey)
            table.column(BaselineSchema.Profiles.revision)
            table.column(BaselineSchema.Profiles.formatVersion)
            table.column(BaselineSchema.Profiles.signature)
        })

        try connection.run(BaselineSchema.Posts.table.create(ifNotExists: true) { table in
            table.column(BaselineSchema.Posts.id, primaryKey: true)
            table.column(BaselineSchema.Posts.posterId)
            table.column(BaselineSchema.Posts.description)
            table.column(BaselineSchema.Posts.postVisibility)
            table.column(BaselineSchema.Posts.images)
            table.column(BaselineSchema.Posts.receivedAt)
            table.column(BaselineSchema.Posts.createdAt)
            table.column(BaselineSchema.Posts.formatVersion)
            table.column(BaselineSchema.Posts.signature)
        })

        try connection.execute("""
            CREATE TABLE IF NOT EXISTS postFiles (
                postId TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
                name TEXT NOT NULL, PRIMARY KEY(postId, name)
            )
            """)
        try connection.run(BaselineSchema.ProfilePhotos.table.create(ifNotExists: true) { table in
            table.column(BaselineSchema.ProfilePhotos.profileId, primaryKey: true)
            table.column(BaselineSchema.ProfilePhotos.imageHash)
            table.column(BaselineSchema.ProfilePhotos.revision)
            table.column(BaselineSchema.ProfilePhotos.formatVersion)
            table.column(BaselineSchema.ProfilePhotos.signature)
            table.foreignKey(BaselineSchema.ProfilePhotos.profileId,
                             references: BaselineSchema.Profiles.table,
                             BaselineSchema.Profiles.id, delete: .cascade)
        })

        try connection.run(BaselineSchema.Likes.table.create(ifNotExists: true) { table in
            table.column(BaselineSchema.Likes.postId)
            table.column(BaselineSchema.Likes.profileId)
            table.column(BaselineSchema.Likes.isLiked)
            table.column(BaselineSchema.Likes.sequence)
            table.column(BaselineSchema.Likes.formatVersion)
            table.column(BaselineSchema.Likes.signature)
            table.primaryKey(BaselineSchema.Likes.postId, BaselineSchema.Likes.profileId)
            table.foreignKey(
                BaselineSchema.Likes.postId,
                references: BaselineSchema.Posts.table,
                BaselineSchema.Posts.id,
                delete: .cascade
            )
            table.foreignKey(
                BaselineSchema.Likes.profileId,
                references: BaselineSchema.Profiles.table,
                BaselineSchema.Profiles.id,
                delete: .cascade
            )
        })

        try connection.run(BaselineSchema.Connections.table.create(ifNotExists: true) { table in
            table.column(BaselineSchema.Connections.profileId)
            table.column(BaselineSchema.Connections.connectedProfileId)
            table.column(BaselineSchema.Connections.isConnected)
            table.column(BaselineSchema.Connections.sequence)
            table.column(BaselineSchema.Connections.formatVersion)
            table.column(BaselineSchema.Connections.signature)
            table.primaryKey(
                BaselineSchema.Connections.profileId,
                BaselineSchema.Connections.connectedProfileId
            )
            table.foreignKey(
                BaselineSchema.Connections.profileId,
                references: BaselineSchema.Profiles.table,
                BaselineSchema.Profiles.id,
                delete: .cascade
            )
            table.foreignKey(
                BaselineSchema.Connections.connectedProfileId,
                references: BaselineSchema.Profiles.table,
                BaselineSchema.Profiles.id,
                delete: .cascade
            )
        })

        try connection.run(BaselineSchema.Comments.table.create(ifNotExists: true) { table in
            table.column(BaselineSchema.Comments.id, primaryKey: true)
            table.column(BaselineSchema.Comments.postId)
            table.column(BaselineSchema.Comments.authorId)
            table.column(BaselineSchema.Comments.body)
            table.column(BaselineSchema.Comments.createdAt)
            table.column(BaselineSchema.Comments.formatVersion)
            table.column(BaselineSchema.Comments.signature)
            table.foreignKey(
                BaselineSchema.Comments.postId,
                references: BaselineSchema.Posts.table,
                BaselineSchema.Posts.id,
                delete: .cascade
            )
            table.foreignKey(
                BaselineSchema.Comments.authorId,
                references: BaselineSchema.Profiles.table,
                BaselineSchema.Profiles.id,
                delete: .cascade
            )
        })

        try connection.execute("""
            CREATE TABLE IF NOT EXISTS deletions (
                entityKind TEXT NOT NULL CHECK (entityKind IN ('post', 'comment')),
                entityId TEXT NOT NULL,
                authorId TEXT NOT NULL,
                deletedAt REAL NOT NULL,
                sequence INTEGER NOT NULL,
                formatVersion INTEGER NOT NULL,
                signature BLOB NOT NULL,
                PRIMARY KEY (entityKind, entityId, authorId)
            )
            """)

        try connection.execute("CREATE INDEX IF NOT EXISTS likes_postId ON likes(postId)")
        try connection.execute("CREATE INDEX IF NOT EXISTS comments_postId ON comments(postId)")
        try connection.execute("CREATE INDEX IF NOT EXISTS connections_profileId ON connections(profileId)")

        try connection.run(BaselineSchema.AppState.table.create(ifNotExists: true) { table in
            table.column(BaselineSchema.AppState.key, primaryKey: true)
            table.column(BaselineSchema.AppState.value)
        })
    }

    private static func feedIndexes(_ connection: Connection) throws {
        for column in ["receivedAt", "createdAt"] {
            try connection.execute("CREATE INDEX IF NOT EXISTS feed_\(column) ON posts(\(column) DESC, id DESC)")
        }
    }

    private static func authorIndexes(_ connection: Connection) throws {
        for column in ["receivedAt", "createdAt"] {
            try connection.execute("CREATE INDEX IF NOT EXISTS author_\(column) ON posts(posterId, \(column) DESC, id DESC)")
        }
    }
}
