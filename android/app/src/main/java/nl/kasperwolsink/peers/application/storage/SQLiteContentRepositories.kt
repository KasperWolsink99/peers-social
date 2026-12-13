package nl.kasperwolsink.peers.application.storage

import com.google.gson.Gson
import nl.kasperwolsink.peers.application.domain.PostImage
import android.content.ContentValues
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.util.AtomicFile
import java.io.File
import java.util.UUID
import nl.kasperwolsink.peers.application.api.InteractionRepository
import nl.kasperwolsink.peers.application.api.PostRepository
import nl.kasperwolsink.peers.application.domain.Comment
import nl.kasperwolsink.peers.application.domain.DeletedEntityKind
import nl.kasperwolsink.peers.application.domain.DeletionTombstone
import nl.kasperwolsink.peers.application.domain.Like
import nl.kasperwolsink.peers.application.domain.Post
import nl.kasperwolsink.peers.application.domain.PostVisibility

internal fun createContentSchema(database: SQLiteDatabase) {
    database.execSQL("""CREATE TABLE IF NOT EXISTS posts (
        id TEXT PRIMARY KEY NOT NULL, poster_id TEXT NOT NULL REFERENCES profiles(id),
        description TEXT NOT NULL, post_visibility INTEGER NOT NULL CHECK(post_visibility IN (1, 2)),
        images TEXT NOT NULL,
        created_at INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL)""")
    database.execSQL("""CREATE TABLE IF NOT EXISTS comments (
        id TEXT PRIMARY KEY NOT NULL, post_id TEXT NOT NULL REFERENCES posts(id) ON DELETE CASCADE,
        author_id TEXT NOT NULL REFERENCES profiles(id), body TEXT NOT NULL,
        created_at INTEGER NOT NULL, format_version INTEGER NOT NULL, signature BLOB NOT NULL)""")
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
}

private fun UUID.storageId() = toString().uppercase(java.util.Locale.ROOT)
private fun Cursor.string(name: String) = getString(getColumnIndexOrThrow(name))
private fun Cursor.bytes(name: String) = getBlob(getColumnIndexOrThrow(name))
private fun Cursor.number(name: String) = getLong(getColumnIndexOrThrow(name))
private fun Cursor.uuid(name: String) = UUID.fromString(string(name))
private fun <T> SQLiteDatabase.rows(query: String, decode: (Cursor) -> T): List<T> =
    rawQuery(query, null).use { cursor -> buildList { while (cursor.moveToNext()) add(decode(cursor)) } }

private fun SQLiteDatabase.isDeleted(kind: DeletedEntityKind, id: UUID, author: String): Boolean =
    rawQuery("SELECT 1 FROM deletions WHERE entity_kind = ? AND entity_id = ? AND author_id = ?",
        arrayOf(kind.value, id.storageId(), author)).use { it.moveToFirst() }

private inline fun SQLiteDatabase.transaction(action: () -> Unit) {
    beginTransaction()
    try { action(); setTransactionSuccessful() } finally { endTransaction() }
}

internal class SQLitePostRepository(
    private val database: SQLiteDatabase, private val directory: File,
) : PostRepository {
    private val gson = Gson()

    override fun loadPosts(): List<Post> = database.rows("SELECT * FROM posts ORDER BY created_at DESC, rowid DESC") {
        Post(it.uuid("id"), it.string("poster_id"), it.string("description"),
            PostVisibility.fromValue(it.number("post_visibility").toInt()),
            gson.fromJson(it.string("images"), Array<PostImage>::class.java).toList(),
            it.number("created_at"), it.number("format_version").toInt(), it.bytes("signature"))
    }

    override fun save(post: Post) {
        database.transaction {
            if (!database.isDeleted(DeletedEntityKind.POST, post.id, post.posterId)) {
                val values = ContentValues().apply {
                    put("id", post.id.storageId()); put("poster_id", post.posterId)
                    put("description", post.description); put("images", gson.toJson(post.images))
                    put("post_visibility", post.postVisibility.value)
                    put("created_at", post.createdAt)
                    put("format_version", post.formatVersion); put("signature", post.signature)
                }
                // Preserve comments and likes on a repeated write; REPLACE would cascade.
                if (database.update("posts", values, "id = ?", arrayOf(post.id.storageId())) == 0) {
                    database.insertOrThrow("posts", null, values)
                }
            }
        }
    }

    override fun saveImage(image: PostImage, data: ByteArray) {
        require(image.matches(data))
        if (loadImage(image) == null) writeAtomic(File(directory, image.fileName), data)
        AtomicFile(File(staging, image.fileName)).delete()
    }

    override fun loadImage(image: PostImage): ByteArray? =
        readAtomic(File(directory, image.fileName))?.takeIf(image::matches)

    // Separate from published images: feed refreshes prune unreferenced files.
    private val staging = File(directory, "incoming")

    override fun stagedImage(image: PostImage): ByteArray? =
        readAtomic(File(staging, image.fileName))?.takeIf(image::matches)

    override fun stageImage(image: PostImage, data: ByteArray) {
        require(image.matches(data))
        writeAtomic(File(staging, image.fileName), data)
        checkNotNull(staging.listFiles()).filter { it.name.length == 64 }
            .sortedByDescending { it.lastModified() }.drop(32).forEach { check(it.delete()) }
    }

    override fun removeUnusedImages() {
        if (!directory.exists()) return
        val used = loadPosts().flatMap { it.images.map { image -> image.fileName } }.toSet()
        val files = checkNotNull(directory.listFiles()) { "Could not list post images." }
        for (file in files) {
            val name = file.name.removeSuffix(".bak").removeSuffix(".new")
            if (name.matches(Regex("[0-9a-f]{64}")) && name !in used) {
                // Recovery files must not restore an image after its post was deleted.
                AtomicFile(File(directory, name)).delete()
                check(!file.exists()) { "Could not remove unused post image." }
            }
        }
    }
}

internal class SQLiteInteractionRepository(private val database: SQLiteDatabase) : InteractionRepository {
    override fun loadComments(): List<Comment> = database.rows("SELECT * FROM comments ORDER BY created_at ASC, rowid ASC") {
        Comment(it.uuid("id"), it.uuid("post_id"), it.string("author_id"), it.string("body"),
            it.number("created_at"), it.number("format_version").toInt(), it.bytes("signature"))
    }
    override fun loadLikes(): List<Like> = database.rows("SELECT * FROM likes ORDER BY rowid") {
        Like(it.uuid("post_id"), it.string("profile_id"), it.number("is_liked") != 0L,
            it.number("sequence"), it.number("format_version").toInt(), it.bytes("signature"))
    }
    override fun loadDeletions(): List<DeletionTombstone> = database.rows("SELECT * FROM deletions ORDER BY rowid") {
        DeletionTombstone(DeletedEntityKind.entries.single { kind -> kind.value == it.string("entity_kind") },
            it.uuid("entity_id"), it.string("author_id"), it.number("deleted_at"),
            it.number("sequence"), it.number("format_version").toInt(), it.bytes("signature"))
    }
    override fun save(comment: Comment) {
        database.transaction {
            if (!database.isDeleted(DeletedEntityKind.COMMENT, comment.id, comment.authorId)) {
                val values = ContentValues().apply {
                    put("id", comment.id.storageId()); put("post_id", comment.postId.storageId())
                    put("author_id", comment.authorId); put("body", comment.body)
                    put("created_at", comment.createdAt); put("format_version", comment.formatVersion)
                    put("signature", comment.signature)
                }
                check(database.insertWithOnConflict("comments", null, values, SQLiteDatabase.CONFLICT_REPLACE) != -1L)
            }
        }
    }
    override fun save(like: Like) {
        database.transaction {
            val previous = database.rawQuery("SELECT sequence FROM likes WHERE post_id = ? AND profile_id = ?",
                arrayOf(like.postId.storageId(), like.profileId)).use { if (it.moveToFirst()) it.getLong(0) else null }
            if (previous == null || previous < like.sequence) {
                val values = ContentValues().apply {
                    put("post_id", like.postId.storageId()); put("profile_id", like.profileId)
                    put("is_liked", if (like.isLiked) 1 else 0); put("sequence", like.sequence)
                    put("format_version", like.formatVersion); put("signature", like.signature)
                }
                check(database.insertWithOnConflict("likes", null, values, SQLiteDatabase.CONFLICT_REPLACE) != -1L)
            }
        }
    }
    override fun applyDeletion(deletion: DeletionTombstone) {
        database.transaction {
            val args = arrayOf(deletion.entityKind.value, deletion.entityId.storageId(), deletion.authorId)
            val previous = database.rawQuery("""SELECT sequence FROM deletions
                WHERE entity_kind = ? AND entity_id = ? AND author_id = ?""", args)
                .use { if (it.moveToFirst()) it.getLong(0) else null }
            if (previous == null || previous < deletion.sequence) {
                val values = ContentValues().apply {
                    put("entity_kind", deletion.entityKind.value); put("entity_id", deletion.entityId.storageId())
                    put("author_id", deletion.authorId); put("deleted_at", deletion.deletedAt)
                    put("sequence", deletion.sequence); put("format_version", deletion.formatVersion)
                    put("signature", deletion.signature)
                }
                check(database.insertWithOnConflict("deletions", null, values, SQLiteDatabase.CONFLICT_REPLACE) != -1L)
                if (deletion.entityKind == DeletedEntityKind.POST) {
                    database.delete("posts", "id = ? AND poster_id = ?", arrayOf(deletion.entityId.storageId(), deletion.authorId))
                } else {
                    database.delete("comments", "id = ? AND author_id = ?", arrayOf(deletion.entityId.storageId(), deletion.authorId))
                }
            }
        }
    }
}
