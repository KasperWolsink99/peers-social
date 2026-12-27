package nl.kasperwolsink.peers.application.storage

import android.app.Application
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import java.io.File
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.SQLiteMode

@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class, sdk = [35])
@SQLiteMode(SQLiteMode.Mode.NATIVE)
class DatabaseMigrationsTest {
    @get:Rule val folder = TemporaryFolder()
    private lateinit var db: SQLiteDatabase
    private val latest = 6
    private val indexes = listOf("author_created_at", "author_received_at", "feed_created_at", "feed_received_at")

    @Before
    fun setUp() {
        db = SQLiteDatabase.openOrCreateDatabase(File(folder.root, "peers.sqlite"), null)
        db.setForeignKeyConstraintsEnabled(true)
    }

    @After
    fun tearDown() = db.close()

    private fun open() = SQLiteRepositories.open(folder.root).close()

    private fun seed(version: Int = 0) {
        val sql = checkNotNull(javaClass.getResourceAsStream("/peers-v0.2.1.sql"))
            .bufferedReader().use { it.readText() }
        sql.split(';').filter { it.isNotBlank() }.forEach { db.execSQL(it.trim()) }
        if (version == 1) indexes.forEach { db.execSQL("DROP INDEX $it") }
        db.version = version
    }

    private fun rows(sql: String): List<List<Any?>> = db.rawQuery(sql, null).use { cursor ->
        buildList {
            while (cursor.moveToNext()) {
                add(List(cursor.columnCount) { index ->
                    when (cursor.getType(index)) {
                        Cursor.FIELD_TYPE_BLOB -> cursor.getBlob(index).toList()
                        else -> cursor.getString(index)
                    }
                })
            }
        }
    }

    private fun snapshot() = rows(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT GLOB 'sqlite_*' AND name NOT IN ('android_metadata','sync_batches','sync_members','comment_likes')"
    ).associate { (name) -> name to rows("SELECT rowid, * FROM \"$name\" ORDER BY rowid") }

    private fun postIndexes() = rows(
        "SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='posts' AND sql IS NOT NULL ORDER BY name"
    ).map { it.single() }

    private fun assertCurrent() {
        assertEquals(latest, db.version)
        assertTrue(rows("SELECT comment_id, post_id, profile_id, is_liked, sequence, format_version, signature FROM comment_likes").isEmpty())
        assertTrue(rows("SELECT id, peer, started, activity, completed FROM sync_batches").isEmpty())
        assertTrue(rows("SELECT post, batch, receipt FROM sync_members").isEmpty())
        assertEquals(indexes, postIndexes())
        assertTrue(rows("PRAGMA foreign_key_check").isEmpty())
    }

    @Test
    fun interruptedBatchSurvivesReopenUntilInactivityOrSuccess() {
        val storage = SQLiteRepositories.open(folder.root)
        val batch = storage.posts.resumeBatch("peer", 0)
        storage.posts.progressBatch(batch.id, 60_000)
        storage.close()
        val reopened = SQLiteRepositories.open(folder.root)
        try {
            val posts = reopened.posts
            assertEquals(batch, posts.resumeBatch("peer", 1_860_000))
            assertTrue(batch != posts.resumeBatch("other", 1_860_000))
            val expired = posts.resumeBatch("peer", 1_860_001)
            assertTrue(batch != expired)
            posts.finishBatch("peer", 1_860_002)
            assertTrue(expired != posts.resumeBatch("peer", 1_860_003))
        } finally {
            reopened.close()
        }
    }

    @Test
    fun freshInstallCreatesCurrentSchema() {
        open()
        assertCurrent()
        assertEquals(13, snapshot().size)
        assertTrue(rows("SELECT * FROM activities").isEmpty())
        assertEquals(listOf(listOf("0", "0")), rows("SELECT seen, feed_boundary FROM activity_state"))
    }

    @Test
    fun adoptsUnversionedReleaseWithoutChangingIdentityOrContent() {
        seed()
        val before = snapshot()
        open()
        assertCurrent()
        assertEquals(before, snapshot() - setOf("activity_state", "activities"))
    }

    @Test
    fun upgradesFromV1ThroughBothIndexMigrations() {
        seed(1)
        val before = snapshot()
        open()
        assertCurrent()
        assertEquals(before, snapshot() - setOf("activity_state", "activities"))
    }

    @Test
    fun upgradeFromV5PreservesPostLikesAndCascadesCommentLikes() {
        seed(3)
        open()
        db.execSQL("DROP TABLE comment_likes")
        db.version = 5
        val before = snapshot()
        open()
        assertCurrent()
        assertEquals(before, snapshot())
        db.execSQL("INSERT INTO comment_likes VALUES ('comment','post','peer',1,1,2,X'01')")
        db.execSQL("DELETE FROM comments WHERE id = 'comment'")
        assertTrue(rows("SELECT * FROM comment_likes").isEmpty())
        assertEquals(before["likes"], snapshot()["likes"])
    }

    @Test
    fun upgradeFromV4PreservesStandalonePosts() {
        seed(3)
        open()
        // Recreate the V4 layout with its activity triggers and existing posts.
        db.execSQL("DROP TABLE comment_likes")
        db.execSQL("DROP TABLE sync_members")
        db.execSQL("DROP TABLE sync_batches")
        db.version = 4
        val before = snapshot()
        open()
        assertCurrent()
        assertEquals(before, snapshot())
    }

    @Test
    fun upgradeFromV2SkipsFeedIndexes() {
        seed(2)
        // Leave one V2 index missing to detect an unexpected replay.
        for (name in indexes - "feed_received_at") db.execSQL("DROP INDEX $name")
        open()
        assertEquals(latest, db.version)
        assertEquals(indexes - "feed_created_at", postIndexes())
    }

    @Test
    fun upgradeFromV3RecordsOnlyFutureActivityAndCascadesDeletes() {
        seed(3)
        val before = snapshot()
        open()
        assertCurrent()
        assertEquals(before, snapshot() - setOf("activity_state", "activities"))
        assertTrue(rows("SELECT * FROM activities").isEmpty())
        db.execSQL("INSERT INTO comments VALUES ('new','post','peer','Hello',100,1,X'03')")
        db.execSQL("INSERT INTO comments VALUES ('own','post','me','Reply',101,1,X'04')")
        db.execSQL("INSERT OR REPLACE INTO likes VALUES ('post','peer',1,3,1,X'05')")
        db.execSQL("UPDATE activity_state SET seen=2, feed_boundary=2")
        open()
        assertEquals(listOf(listOf("2", "2")), rows("SELECT seen, feed_boundary FROM activity_state"))
        assertEquals(listOf(listOf("comment"), listOf("like")), rows("SELECT kind FROM activities ORDER BY id"))
        db.execSQL("INSERT OR REPLACE INTO likes VALUES ('post','peer',0,4,1,X'06')")
        db.execSQL("DELETE FROM comments WHERE id='new'")
        assertTrue(rows("SELECT * FROM activities").isEmpty())
        db.execSQL("INSERT INTO posts VALUES ('other','peer','Hi',2,'[]',100,90,1,X'07')")
        assertEquals(listOf(listOf("post", "2")), rows("SELECT kind, batch FROM activities"))
        db.execSQL("DELETE FROM posts WHERE id='other'")
        assertTrue(rows("SELECT * FROM activities").isEmpty())
    }

    @Test
    fun repeatOpenDoesNotReplayCompletedSteps() {
        open()
        db.execSQL("DROP INDEX feed_created_at")
        open()
        assertEquals(latest, db.version)
        assertEquals(indexes - "feed_created_at", postIndexes())
    }

    @Test
    fun failedV3RollsBackV2AndCanBeRetried() {
        seed(1)
        db.execSQL("ALTER TABLE posts RENAME COLUMN poster_id TO missing")
        val before = snapshot()
        assertThrows(SQLiteException::class.java) { open() }
        assertEquals(1, db.version)
        assertTrue(postIndexes().isEmpty())
        assertEquals(before, snapshot())
        db.execSQL("ALTER TABLE posts RENAME COLUMN missing TO poster_id")
        open()
        assertCurrent()
        assertEquals(before, snapshot() - setOf("activity_state", "activities"))
    }

    private fun assertRejected() {
        val version = db.version
        val before = snapshot()
        val schema = rows("SELECT * FROM sqlite_master ORDER BY name")
        assertThrows(IllegalStateException::class.java) { open() }
        assertEquals(version, db.version)
        assertEquals(schema, rows("SELECT * FROM sqlite_master ORDER BY name"))
        assertEquals(before, snapshot())
    }

    @Test
    fun refusesUnknownUnversionedSchema() {
        seed()
        db.execSQL("ALTER TABLE profiles ADD COLUMN unfamiliar TEXT")
        assertRejected()
    }

    @Test
    fun refusesNewerSchema() {
        seed(latest + 1)
        assertRejected()
    }
}
