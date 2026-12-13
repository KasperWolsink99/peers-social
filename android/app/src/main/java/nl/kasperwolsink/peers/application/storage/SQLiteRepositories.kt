package nl.kasperwolsink.peers.application.storage

import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import java.io.File
import nl.kasperwolsink.peers.application.api.ApplicationRepositories
import nl.kasperwolsink.peers.application.api.InteractionRepository
import nl.kasperwolsink.peers.application.api.ProfileRepository
import nl.kasperwolsink.peers.application.api.ProfilePhotoRepository
import nl.kasperwolsink.peers.application.domain.PostVisibility
import nl.kasperwolsink.peers.application.domain.Profile
import nl.kasperwolsink.peers.application.domain.ProfilePhoto
import nl.kasperwolsink.peers.application.api.ConnectionRepository
import nl.kasperwolsink.peers.application.domain.ProfileConnection
import android.database.Cursor
import nl.kasperwolsink.peers.application.sync.SyncMetadataStore

object SQLiteRepositories {
    fun open(
        directory: File,
        decorateInteractions: (InteractionRepository) -> InteractionRepository = { it },
    ): ApplicationRepositories {
        check(directory.isDirectory || directory.mkdirs()) { "Could not create database directory." }
        val database = SQLiteDatabase.openOrCreateDatabase(File(directory, "peers.sqlite"), null)
        try {
            database.setForeignKeyConstraintsEnabled(true)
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
            createContentSchema(database)
            database.execSQL("""CREATE TABLE IF NOT EXISTS connections (
                profile_id TEXT NOT NULL REFERENCES profiles(id), connected_profile_id TEXT NOT NULL REFERENCES profiles(id),
                is_connected INTEGER NOT NULL, sequence INTEGER NOT NULL,
                format_version INTEGER NOT NULL, signature BLOB NOT NULL,
                PRIMARY KEY(profile_id, connected_profile_id))""")
            database.execSQL("""CREATE TABLE IF NOT EXISTS sync_metadata (
                profile_id TEXT PRIMARY KEY NOT NULL, last_sync_at INTEGER NOT NULL)""")
            return ApplicationRepositories(SQLiteProfileRepository(database),
                SQLiteProfilePhotoRepository(database, File(directory, "ProfilePhotos")),
                SQLitePostRepository(database, File(directory, "Images")),
                decorateInteractions(SQLiteInteractionRepository(database)), SQLiteConnectionRepository(database),
                SQLiteSyncMetadataStore(database), database::close)
        } catch (error: Exception) {
            database.close()
            throw error
        }
    }
}

private class SQLiteSyncMetadataStore(private val database: SQLiteDatabase) : SyncMetadataStore {
    override fun lastSyncDate(profileId: String): Long? = database.rawQuery(
        "SELECT last_sync_at FROM sync_metadata WHERE profile_id = ?", arrayOf(profileId))
        .use { if (it.moveToFirst()) it.getLong(0) else null }
    override fun setLastSyncDate(profileId: String, date: Long) {
        val values = ContentValues().apply { put("profile_id", profileId); put("last_sync_at", date) }
        check(database.insertWithOnConflict("sync_metadata", null, values, SQLiteDatabase.CONFLICT_REPLACE) != -1L)
    }
}

private class SQLiteProfileRepository(private val database: SQLiteDatabase) : ProfileRepository {
    private fun decode(row: Cursor): Profile {
        fun string(name: String) = row.getString(row.getColumnIndexOrThrow(name))
        fun bytes(name: String) = row.getBlob(row.getColumnIndexOrThrow(name))
        fun number(name: String) = row.getLong(row.getColumnIndexOrThrow(name))
        return Profile(string("id"), bytes("public_key"), string("username"), string("name"), string("bio"),
            PostVisibility.fromValue(number("post_visibility").toInt()), number("connection_count").toInt(),
            number("revision"), number("format_version").toInt(), bytes("signature"))
    }
    override fun loadProfiles(): List<Profile> = database.rawQuery("SELECT * FROM profiles ORDER BY rowid", null).use { row ->
        buildList { while (row.moveToNext()) add(decode(row)) }
    }
    override fun loadCurrent(): Profile? = database.rawQuery("""SELECT p.* FROM profiles p
        JOIN app_state s ON s.value = p.id WHERE s.key = 'current_profile_id'""", null).use { row ->
        if (!row.moveToFirst()) return@use null
        decode(row)
    }

    override fun save(profile: Profile) {
        val values = ContentValues().apply {
            put("id", profile.id); put("public_key", profile.publicKey)
            put("username", profile.username); put("name", profile.name); put("bio", profile.bio)
            put("post_visibility", profile.postVisibility.value); put("connection_count", profile.connectionCount)
            put("revision", profile.revision); put("format_version", profile.formatVersion)
            put("signature", profile.signature)
        }
        // Update without REPLACE: preserve all referencing rows.
        if (database.update("profiles", values, "id = ?", arrayOf(profile.id)) == 0) {
            database.insertOrThrow("profiles", null, values)
        }
    }

    override fun saveCurrent(profile: Profile) {
        database.beginTransaction()
        try {
            save(profile)
            database.execSQL("INSERT OR REPLACE INTO app_state(key, value) VALUES ('current_profile_id', ?)",
                arrayOf(profile.id))
            database.setTransactionSuccessful()
        } finally { database.endTransaction() }
    }
}

private class SQLiteProfilePhotoRepository(
    private val database: SQLiteDatabase, private val directory: File,
) : ProfilePhotoRepository {
    override fun loadPhotos(): List<ProfilePhoto> = database.rawQuery("SELECT * FROM profile_photos ORDER BY rowid", null).use { row ->
        buildList {
            while (row.moveToNext()) add(ProfilePhoto(row.getString(row.getColumnIndexOrThrow("profile_id")),
                row.getBlob(row.getColumnIndexOrThrow("image_hash")), row.getLong(row.getColumnIndexOrThrow("revision")),
                row.getInt(row.getColumnIndexOrThrow("format_version")), row.getBlob(row.getColumnIndexOrThrow("signature"))))
        }
    }
    override fun save(photo: ProfilePhoto, image: ByteArray) {
        writeAtomic(File(directory, photo.profileId), image)
        val values = ContentValues().apply {
            put("profile_id", photo.profileId); put("image_hash", photo.imageHash)
            put("revision", photo.revision); put("format_version", photo.formatVersion); put("signature", photo.signature)
        }
        check(database.insertWithOnConflict("profile_photos", null, values, SQLiteDatabase.CONFLICT_REPLACE) != -1L)
    }
    override fun loadImage(profileId: String): ByteArray? {
        require(profileId.matches(Regex("[0-9a-f]{64}")))
        return readAtomic(File(directory, profileId))
    }
}

private class SQLiteConnectionRepository(private val database: SQLiteDatabase) : ConnectionRepository {
    override fun loadConnections(): List<ProfileConnection> = database.rawQuery("SELECT * FROM connections ORDER BY rowid", null).use { row ->
        buildList {
            while (row.moveToNext()) add(ProfileConnection(row.getString(row.getColumnIndexOrThrow("profile_id")),
                row.getString(row.getColumnIndexOrThrow("connected_profile_id")), row.getInt(row.getColumnIndexOrThrow("is_connected")) != 0,
                row.getLong(row.getColumnIndexOrThrow("sequence")), row.getInt(row.getColumnIndexOrThrow("format_version")),
                row.getBlob(row.getColumnIndexOrThrow("signature"))))
        }
    }
    override fun save(connection: ProfileConnection) {
        val values = ContentValues().apply {
            put("profile_id", connection.profileId); put("connected_profile_id", connection.connectedProfileId)
            put("is_connected", if (connection.isConnected) 1 else 0); put("sequence", connection.sequence)
            put("format_version", connection.formatVersion); put("signature", connection.signature)
        }
        check(database.insertWithOnConflict("connections", null, values, SQLiteDatabase.CONFLICT_REPLACE) != -1L)
    }
}
