package nl.kasperwolsink.peers.application.storage

import com.google.gson.Gson
import nl.kasperwolsink.peers.application.api.SyncBatch
import nl.kasperwolsink.peers.application.api.ActivityEvent
import nl.kasperwolsink.peers.application.api.ActivitySnapshot
import nl.kasperwolsink.peers.application.api.FeedRow
import nl.kasperwolsink.peers.application.api.FeedSort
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

    override var mediaRevision = 0L
        private set
    override val inserted = mutableSetOf<UUID>()
    override fun markActivitySeen(id: Long) =
        database.execSQL("UPDATE activity_state SET seen = max(seen, ?)", arrayOf(id))

    override fun closePostBatch(id: Long) =
        database.execSQL("UPDATE activity_state SET feed_boundary = max(feed_boundary, ?)", arrayOf(id))

    override fun activity(distances: Map<String, Int>): ActivitySnapshot {
        var seen = 0L
        val events = mutableListOf<ActivityEvent>()
        database.rawQuery("""
            SELECT a.id, a.kind, a.actor, a.post_id, a.batch, a.received_ms, c.body,
                   p.poster_id, p.post_visibility, s.seen
            FROM activities a JOIN posts p ON p.id = a.post_id
            LEFT JOIN comments c ON c.id = a.comment_id
            CROSS JOIN activity_state s ORDER BY a.id DESC
        """, null).use { row ->
            while (row.moveToNext()) {
                seen = row.getLong(9)
                val distance = distances[row.getString(7)] ?: continue
                if (distance > row.getInt(8)) continue
                events.add(ActivityEvent(row.getLong(0), row.getString(1), row.getString(2),
                    UUID.fromString(row.getString(3)), row.getLong(4), row.getLong(5), row.getString(6)))
            }
        }
        return ActivitySnapshot.group(events, seen)
    }

    override var sort: FeedSort
        get() = database.rawQuery("SELECT sort FROM feed_settings WHERE id=1", null).use {
            if (it.moveToFirst()) FeedSort.valueOf(it.getString(0)) else FeedSort.RECEIVED
        }
        set(value) = database.execSQL("INSERT OR REPLACE INTO feed_settings VALUES (1, ?)", arrayOf(value.name))

    override fun loadPosts() = database.rows("SELECT * FROM posts ORDER BY created_at DESC, rowid DESC", ::decode)

    override fun row(id: UUID): FeedRow? =
        database.rawQuery("SELECT * FROM posts WHERE id=?", arrayOf(id.storageId())).use {
            if (it.moveToFirst()) feedRow(it) else null
        }

    override fun page(sort: FeedSort, after: FeedRow?, limit: Int, author: String?, skipBatch: String?): List<FeedRow> {
        val column = if (sort == FeedSort.RECEIVED) "received_at" else "created_at"
        val args = mutableListOf<String>()
        val sql = buildString {
            append("SELECT * FROM posts WHERE 1")
            if (author != null) {
                append(" AND poster_id=?")
                args.add(author)
            }
            if (skipBatch != null) {
                append(" AND id NOT IN (SELECT post FROM sync_members WHERE batch=?)")
                args.add(skipBatch)
            }
            if (after != null) {
                append(" AND ($column, id) < (?, ?)")
                args.add(after.time(sort).toString())
                args.add(after.post.id.storageId())
            }
            append(" ORDER BY $column DESC, id DESC LIMIT $limit")
        }
        return database.rawQuery(sql, args.toTypedArray()).use { cursor ->
            buildList { while (cursor.moveToNext()) add(feedRow(cursor)) }
        }
    }

    private fun decode(it: Cursor) =
        Post(it.uuid("id"), it.string("poster_id"), it.string("description"),
            PostVisibility.fromValue(it.number("post_visibility").toInt()),
            gson.fromJson(it.string("images"), Array<PostImage>::class.java).toList(),
            it.number("created_at"), it.number("format_version").toInt(), it.bytes("signature"))

    // Keep the existing indexed feed cursor at the batch start. Membership
    // stores each post's actual receipt independently of that ordering key.
    private fun feedRow(cursor: Cursor): FeedRow {
        val post = decode(cursor)
        val time = cursor.number("received_at")
        return database.rawQuery("SELECT batch, receipt FROM sync_members WHERE post=?",
            arrayOf(post.id.storageId())).use {
            if (it.moveToFirst()) FeedRow(post, it.getLong(1), SyncBatch(it.getString(0), time))
            else FeedRow(post, time)
        }
    }

    override fun members(id: String, distances: Map<String, Int>): List<UUID> =
        database.rawQuery("""SELECT id, poster_id, post_visibility FROM sync_members JOIN posts ON post=id
            WHERE batch=? ORDER BY created_at DESC, id DESC""", arrayOf(id)).use { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    val distance = distances[cursor.getString(1)] ?: continue
                    if (distance <= cursor.getInt(2)) add(UUID.fromString(cursor.getString(0)))
                }
            }
        }

    override fun resumeBatch(peer: String, now: Long): SyncBatch {
        val existing = database.rawQuery("SELECT id, started, activity FROM sync_batches WHERE peer=? AND completed IS NULL",
            arrayOf(peer)).use {
            if (it.moveToFirst() && now - it.getLong(2) in 0L..1_800_000L)
                SyncBatch(it.getString(0), it.getLong(1)) else null
        }
        if (existing != null) return existing
        finishBatch(peer, now)
        val batch = SyncBatch(UUID.randomUUID().toString(), now)
        database.execSQL("INSERT INTO sync_batches(id, peer, started, activity) VALUES (?, ?, ?, ?)",
            arrayOf<Any>(batch.id, peer, now, now))
        return batch
    }

    override fun finishBatch(peer: String, now: Long) {
        database.execSQL("UPDATE sync_batches SET completed=? WHERE peer=? AND completed IS NULL", arrayOf<Any>(now, peer))
    }

    override fun progressBatch(id: String, now: Long) {
        database.execSQL("UPDATE sync_batches SET activity=? WHERE id=?", arrayOf<Any>(now, id))
    }

    override fun save(post: Post, receivedAt: Long, batch: SyncBatch?) {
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
                    values.put("received_at", batch?.started ?: receivedAt)
                    database.insertOrThrow("posts", null, values)
                    if (batch != null) {
                        database.execSQL("INSERT INTO sync_members VALUES (?, ?, ?)",
                            arrayOf<Any>(post.id.storageId(), batch.id, receivedAt))
                        progressBatch(batch.id, receivedAt)
                    }
                }
                database.delete("post_files", "post_id=?", arrayOf(post.id.storageId()))
                for (image in post.images) {
                    database.execSQL("INSERT OR IGNORE INTO post_files VALUES (?, ?)",
                        arrayOf(post.id.storageId(), image.fileName))
                }
            }
        }
        inserted.add(post.id)
    }

    override fun saveImage(image: PostImage, data: ByteArray) {
        require(image.matches(data))
        if (loadImage(image) == null) {
            writeAtomic(File(directory, image.fileName), data)
            mediaRevision++
        }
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
        val used = database.rows("SELECT DISTINCT name FROM post_files") { it.getString(0) }.toSet()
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
    override val deletedPosts = mutableSetOf<UUID>()
    override val changedInteractions = mutableSetOf<UUID>()
    private fun postFilter(id: UUID?) = if (id == null) "" else "WHERE post_id='${id.storageId()}'"

    override fun comment(id: UUID): Comment? =
        database.rawQuery("SELECT * FROM comments WHERE id=?", arrayOf(id.storageId())).use {
            if (it.moveToFirst()) decodeComment(it) else null
        }

    override fun loadComments(postId: UUID?) = database.rows(
        "SELECT * FROM comments ${postFilter(postId)} ORDER BY created_at ASC, rowid ASC", ::decodeComment)

    private fun decodeComment(it: Cursor) =
        Comment(it.uuid("id"), it.uuid("post_id"), it.string("author_id"), it.string("body"),
            it.number("created_at"), it.number("format_version").toInt(), it.bytes("signature"))

    override fun loadLikes(postId: UUID?): List<Like> = database.rows("""
        SELECT post_id, profile_id, is_liked, sequence, format_version, signature, NULL AS comment_id
        FROM likes ${postFilter(postId)}
        UNION ALL SELECT post_id, profile_id, is_liked, sequence, format_version, signature, comment_id
        FROM comment_likes ${postFilter(postId)}
    """) {
        Like(it.uuid("post_id"), it.string("profile_id"), it.number("is_liked") != 0L,
            it.number("sequence"), it.number("format_version").toInt(), it.bytes("signature"),
            if (it.isNull(it.getColumnIndexOrThrow("comment_id"))) null else it.uuid("comment_id"))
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
                check(database.insertWithOnConflict("comments", null, values, SQLiteDatabase.CONFLICT_ABORT) != -1L)
            }
        }
        changedInteractions.add(comment.postId)
    }
    override fun save(like: Like) {
        database.transaction {
            val table = if (like.commentId == null) "likes" else "comment_likes"
            val target = if (like.commentId == null) "post_id" else "comment_id"
            val previous = database.rawQuery("SELECT sequence FROM $table WHERE $target = ? AND profile_id = ?",
                arrayOf((like.commentId ?: like.postId).storageId(), like.profileId)).use { if (it.moveToFirst()) it.getLong(0) else null }
            if (previous == null || previous < like.sequence) {
                val values = ContentValues().apply {
                    like.commentId?.let { put("comment_id", it.storageId()) }
                    put("post_id", like.postId.storageId()); put("profile_id", like.profileId)
                    put("is_liked", if (like.isLiked) 1 else 0); put("sequence", like.sequence)
                    put("format_version", like.formatVersion); put("signature", like.signature)
                }
                check(database.insertWithOnConflict(table, null, values, SQLiteDatabase.CONFLICT_REPLACE) != -1L)
            }
        }
        changedInteractions.add(like.postId)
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
                    if (database.delete("posts", "id = ? AND poster_id = ?", arrayOf(deletion.entityId.storageId(), deletion.authorId)) > 0) {
                        deletedPosts.add(deletion.entityId)
                    }
                } else {
                    database.rawQuery("SELECT post_id FROM comments WHERE id=?", arrayOf(deletion.entityId.storageId())).use {
                        if (it.moveToFirst()) changedInteractions.add(it.uuid("post_id"))
                    }
                    database.delete("comments", "id = ? AND author_id = ?", arrayOf(deletion.entityId.storageId(), deletion.authorId))
                }
            }
        }
    }
}
