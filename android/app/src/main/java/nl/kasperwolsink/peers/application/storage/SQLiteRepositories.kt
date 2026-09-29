package nl.kasperwolsink.peers.application.storage

import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import java.io.File
import nl.kasperwolsink.peers.application.api.ApplicationRepositories
import nl.kasperwolsink.peers.application.api.ProfileRepository
import nl.kasperwolsink.peers.application.api.ProfilePhotoRepository
import nl.kasperwolsink.peers.application.domain.PostVisibility
import nl.kasperwolsink.peers.application.domain.Profile
import nl.kasperwolsink.peers.application.domain.ProfilePhoto

object SQLiteRepositories {
    fun open(directory: File): ApplicationRepositories {
        check(directory.isDirectory || directory.mkdirs()) { "Could not create database directory." }
        val database = SQLiteDatabase.openOrCreateDatabase(File(directory, "peers.sqlite"), null)
        try {
            database.setForeignKeyConstraintsEnabled(true)
            database.execSQL("""CREATE TABLE IF NOT EXISTS profiles (
                id TEXT PRIMARY KEY NOT NULL, public_key BLOB NOT NULL,
                username TEXT NOT NULL, name TEXT NOT NULL, bio TEXT NOT NULL,
                post_visibility INTEGER NOT NULL CHECK(post_visibility BETWEEN 1 AND 3),
                connection_count INTEGER NOT NULL, revision INTEGER NOT NULL,
                format_version INTEGER NOT NULL, signature BLOB NOT NULL)""")
            database.execSQL("""CREATE TABLE IF NOT EXISTS app_state (
                key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL REFERENCES profiles(id))""")
            database.execSQL("""CREATE TABLE IF NOT EXISTS profile_photos (
                profile_id TEXT PRIMARY KEY NOT NULL REFERENCES profiles(id), image_hash BLOB NOT NULL,
                revision INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL)""")
            createContentSchema(database)
            return ApplicationRepositories(SQLiteProfileRepository(database),
                SQLiteProfilePhotoRepository(database, File(directory, "ProfilePhotos")),
                SQLitePostRepository(database, File(directory, "Images")),
                SQLiteInteractionRepository(database), database::close)
        } catch (error: Exception) {
            database.close()
            throw error
        }
    }
}

private class SQLiteProfileRepository(private val database: SQLiteDatabase) : ProfileRepository {
    override fun loadCurrent(): Profile? = database.rawQuery("""SELECT p.* FROM profiles p
        JOIN app_state s ON s.value = p.id WHERE s.key = 'current_profile_id'""", null).use { row ->
        if (!row.moveToFirst()) return@use null
        fun string(name: String) = row.getString(row.getColumnIndexOrThrow(name))
        fun bytes(name: String) = row.getBlob(row.getColumnIndexOrThrow(name))
        fun number(name: String) = row.getLong(row.getColumnIndexOrThrow(name))
        Profile(string("id"), bytes("public_key"), string("username"), string("name"), string("bio"),
            PostVisibility.fromValue(number("post_visibility").toInt()), number("connection_count").toInt(),
            number("revision"), number("format_version").toInt(), bytes("signature"))
    }

    override fun saveCurrent(profile: Profile) {
        database.beginTransaction()
        try {
            val values = ContentValues().apply {
                put("id", profile.id); put("public_key", profile.publicKey)
                put("username", profile.username); put("name", profile.name); put("bio", profile.bio)
                put("post_visibility", profile.postVisibility.value); put("connection_count", profile.connectionCount)
                put("revision", profile.revision); put("format_version", profile.formatVersion)
                put("signature", profile.signature)
            }
            // Update without REPLACE: preserve referencing photo rows.
            if (database.update("profiles", values, "id = ?", arrayOf(profile.id)) == 0) {
                database.insertOrThrow("profiles", null, values)
            }
            database.execSQL("INSERT OR REPLACE INTO app_state(key, value) VALUES ('current_profile_id', ?)",
                arrayOf(profile.id))
            database.setTransactionSuccessful()
        } finally { database.endTransaction() }
    }
}

private class SQLiteProfilePhotoRepository(
    private val database: SQLiteDatabase, private val directory: File,
) : ProfilePhotoRepository {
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
