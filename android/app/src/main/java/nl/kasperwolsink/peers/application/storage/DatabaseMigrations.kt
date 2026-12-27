package nl.kasperwolsink.peers.application.storage

import android.database.sqlite.SQLiteDatabase

internal object DatabaseMigrations {
    // Position is the version, starting at 1. Append only.
    private val migrations = listOf(::baseline, ::feedIndexes, ::authorIndexes, ::syncBatches)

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
