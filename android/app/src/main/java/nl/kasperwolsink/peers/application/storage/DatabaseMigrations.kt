package nl.kasperwolsink.peers.application.storage

import android.database.sqlite.SQLiteDatabase

internal object DatabaseMigrations {
    // Position is the version, starting at 1. Append only.
    private val migrations = listOf(::baseline, ::feedIndexes, ::authorIndexes, ::activity, ::syncBatches, ::commentLikes)

    private fun commentLikes(db: SQLiteDatabase) {
        db.execSQL("""CREATE TABLE comment_likes (
            comment_id TEXT NOT NULL REFERENCES comments(id) ON DELETE CASCADE,
            post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
            profile_id TEXT NOT NULL REFERENCES profiles(id), is_liked INTEGER NOT NULL,
            sequence INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL,
            PRIMARY KEY(comment_id, profile_id))""")
        db.execSQL("CREATE INDEX comment_likes_post ON comment_likes(post_id)")
    }

    private fun syncBatches(db: SQLiteDatabase) {
        db.execSQL("CREATE TABLE sync_batches (id TEXT PRIMARY KEY NOT NULL, peer TEXT NOT NULL, started INTEGER NOT NULL, activity INTEGER NOT NULL, completed INTEGER)")
        db.execSQL("CREATE UNIQUE INDEX open_batch ON sync_batches(peer) WHERE completed IS NULL")
        db.execSQL("CREATE TABLE sync_members (post TEXT PRIMARY KEY NOT NULL REFERENCES posts(id) ON DELETE CASCADE, batch TEXT NOT NULL REFERENCES sync_batches(id), receipt INTEGER NOT NULL)")
        db.execSQL("CREATE INDEX batch_members ON sync_members(batch)")
    }

    fun apply(database: SQLiteDatabase) {
        database.beginTransaction()
        try {
            val current = database.version
            check(current in 0..migrations.size) { "Unsupported Peers database version $current" }
            for (index in current until migrations.size) {
                migrations[index](database)
                database.version = index + 1
            }
            database.setTransactionSuccessful()
        } finally {
            database.endTransaction()
        }
    }

    // V4. Record receipts atomically with content. Existing rows intentionally stay quiet.
    private fun activity(database: SQLiteDatabase) {
        database.execSQL("""
            CREATE TABLE activity_state (
                id INTEGER PRIMARY KEY CHECK(id = 1), seen INTEGER NOT NULL, feed_boundary INTEGER NOT NULL)
            """)
        database.execSQL("""
            INSERT INTO activity_state VALUES (1, 0, 0)
            """)
        database.execSQL("""
            CREATE TABLE activities (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                kind TEXT NOT NULL, actor TEXT NOT NULL,
                post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
                comment_id TEXT REFERENCES comments(id) ON DELETE CASCADE,
                batch INTEGER NOT NULL DEFAULT 0,
                received_ms INTEGER NOT NULL DEFAULT (CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER)))
            """)
        database.execSQL("""
            CREATE INDEX activity_post ON activities(post_id, actor, kind)
            """)
        database.execSQL("""
            CREATE INDEX activity_comment ON activities(comment_id)
            """)
        database.execSQL("""
            CREATE TRIGGER activity_posts AFTER INSERT ON posts
            WHEN NEW.poster_id != (SELECT value FROM app_state WHERE key = 'current_profile_id')
            BEGIN
                INSERT INTO activities(kind, actor, post_id, batch)
                SELECT 'post', NEW.poster_id, NEW.id, feed_boundary FROM activity_state;
            END
            """)
        database.execSQL("""
            CREATE TRIGGER activity_comments AFTER INSERT ON comments
            WHEN NEW.author_id != (SELECT value FROM app_state WHERE key = 'current_profile_id')
                AND (SELECT poster_id FROM posts WHERE id = NEW.post_id) = (SELECT value FROM app_state WHERE key = 'current_profile_id')
            BEGIN
                INSERT INTO activities(kind, actor, post_id, comment_id)
                VALUES ('comment', NEW.author_id, NEW.post_id, NEW.id);
            END
            """)
        database.execSQL("""
            CREATE TRIGGER activity_like_insert AFTER INSERT ON likes
            WHEN NEW.profile_id != (SELECT value FROM app_state WHERE key = 'current_profile_id')
                AND (SELECT poster_id FROM posts WHERE id = NEW.post_id) = (SELECT value FROM app_state WHERE key = 'current_profile_id')
            BEGIN
                DELETE FROM activities WHERE kind = 'like' AND post_id = NEW.post_id AND actor = NEW.profile_id;
                INSERT INTO activities(kind, actor, post_id)
                SELECT 'like', NEW.profile_id, NEW.post_id WHERE NEW.is_liked = 1;
            END
            """)
    }

    private fun baseline(database: SQLiteDatabase) {
        val existing = tableDefinitions(database)
        if (existing != null) {
            SQLiteDatabase.create(null).use { reference ->
                createBaseline(reference)
                check(existing == tableDefinitions(reference)) { "Unrecognized unversioned Peers database" }
            }
        }
        createBaseline(database)
    }

    private fun tableDefinitions(database: SQLiteDatabase): String? =
        database.rawQuery("""
            SELECT group_concat(sql, char(10)) FROM (
                SELECT sql FROM sqlite_master WHERE type = 'table'
                AND name NOT GLOB 'sqlite_*' AND name != 'android_metadata' ORDER BY name
            )
        """, null).use { rows ->
            check(rows.moveToFirst())
            // The tagged sources used different indentation across the two DDL files.
            rows.getString(0)?.replace(Regex("\\n +"), "\n")
        }

    private fun createBaseline(database: SQLiteDatabase) {
        database.execSQL("""CREATE TABLE IF NOT EXISTS profiles (
            id TEXT PRIMARY KEY NOT NULL, public_key BLOB NOT NULL,
            username TEXT NOT NULL, name TEXT NOT NULL, bio TEXT NOT NULL,
            post_visibility INTEGER NOT NULL CHECK(post_visibility BETWEEN 1 AND 2),
            connection_count INTEGER NOT NULL, revision INTEGER NOT NULL,
            format_version INTEGER NOT NULL, signature BLOB NOT NULL)""")
        database.execSQL("""CREATE TABLE IF NOT EXISTS app_state (
            key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL REFERENCES profiles(id))""")
        database.execSQL("""CREATE TABLE IF NOT EXISTS profile_photos (
            profile_id TEXT PRIMARY KEY NOT NULL REFERENCES profiles(id), image_hash BLOB NOT NULL,
            revision INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL)""")
        database.execSQL("""CREATE TABLE IF NOT EXISTS posts (
            id TEXT PRIMARY KEY NOT NULL, poster_id TEXT NOT NULL REFERENCES profiles(id),
            description TEXT NOT NULL, post_visibility INTEGER NOT NULL CHECK(post_visibility IN (1, 2)),
            images TEXT NOT NULL, received_at INTEGER NOT NULL,
            created_at INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL)""")
        database.execSQL("CREATE TABLE IF NOT EXISTS feed_settings (id INTEGER PRIMARY KEY, sort TEXT NOT NULL)")
        database.execSQL("""CREATE TABLE IF NOT EXISTS post_files (
            post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE, name TEXT NOT NULL,
            PRIMARY KEY(post_id, name))""")
        database.execSQL("""CREATE TABLE IF NOT EXISTS comments (
            id TEXT PRIMARY KEY NOT NULL, post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
            author_id TEXT NOT NULL REFERENCES profiles(id), body TEXT NOT NULL,
            created_at INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL)""")
        database.execSQL("CREATE INDEX IF NOT EXISTS comments_post ON comments(post_id)")
        database.execSQL("""CREATE TABLE IF NOT EXISTS likes (
            post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
            profile_id TEXT NOT NULL REFERENCES profiles(id), is_liked INTEGER NOT NULL,
            sequence INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL,
            PRIMARY KEY(post_id, profile_id))""")
        database.execSQL("""CREATE TABLE IF NOT EXISTS deletions (
            entity_kind TEXT NOT NULL CHECK(entity_kind IN ('post', 'comment')), entity_id TEXT NOT NULL,
            author_id TEXT NOT NULL REFERENCES profiles(id), deleted_at INTEGER NOT NULL,
            sequence INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL,
            PRIMARY KEY(entity_kind, entity_id, author_id))""")
        database.execSQL("""CREATE TABLE IF NOT EXISTS connections (
            profile_id TEXT NOT NULL REFERENCES profiles(id), connected_profile_id TEXT NOT NULL REFERENCES profiles(id),
            is_connected INTEGER NOT NULL, sequence INTEGER NOT NULL,
            format_version INTEGER NOT NULL, signature BLOB NOT NULL,
            PRIMARY KEY(profile_id, connected_profile_id))""")
        database.execSQL("""CREATE TABLE IF NOT EXISTS sync_metadata (
            profile_id TEXT PRIMARY KEY NOT NULL, last_sync_at INTEGER NOT NULL)""")
    }

    private fun feedIndexes(database: SQLiteDatabase) {
        for (column in listOf("received_at", "created_at")) {
            database.execSQL("CREATE INDEX IF NOT EXISTS feed_$column ON posts($column DESC, id DESC)")
        }
    }

    private fun authorIndexes(database: SQLiteDatabase) {
        for (column in listOf("received_at", "created_at")) {
            database.execSQL("CREATE INDEX IF NOT EXISTS author_$column ON posts(poster_id, $column DESC, id DESC)")
        }
    }
}
