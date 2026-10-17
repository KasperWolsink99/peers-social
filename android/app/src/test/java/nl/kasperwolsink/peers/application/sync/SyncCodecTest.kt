package nl.kasperwolsink.peers.application.sync

import com.google.gson.JsonParser
import java.util.UUID
import org.junit.Assert.*
import org.junit.Test
import nl.kasperwolsink.peers.application.domain.*

class SyncCodecTest {
    private val id = UUID.fromString("00112233-4455-6677-8899-aabbccddeeff")

    @Test fun inventoryMatchesSwiftUuidKeyedDictionaryAndBase64Encoding() {
        val inventory = SyncInventory(posts = setOf(id), images = mapOf(id to byteArrayOf(1, 2, 3)))
        val encoded = SyncCodec.encodeInventory(inventory)
        val expected = JsonParser.parseString("""{
            "profiles":{},"connections":{},"posts":["00112233-4455-6677-8899-AABBCCDDEEFF"],
            "images":["00112233-4455-6677-8899-AABBCCDDEEFF","AQID"],
            "profilePhotos":{},"likes":{},"comments":[],"deletions":{}
        }""")
        assertEquals(expected, encoded)
        assertEquals(inventory, SyncCodec.decodeInventory(expected))
        assertEquals(inventory.hashCode(), SyncCodec.decodeInventory(expected).hashCode())
        assertEquals(JsonParser.parseString("[]"), SyncCodec.encodeInventory(SyncInventory()).get("images"))
    }

    @Test fun packetsAndEnumCasesUseTheSwiftCodableShape() {
        val packet = """{"transferId":"00112233-4455-6677-8899-AABBCCDDEEFF","index":0,"count":1,"data":"AAH/"}"""
        val decoded = SyncCodec.decodePacket(packet.toByteArray())
        assertEquals(id, decoded.transferId)
        assertArrayEquals(byteArrayOf(0, 1, -1), decoded.data)
        assertEquals(JsonParser.parseString(packet), JsonParser.parseString(SyncCodec.encodePacket(decoded).toString(Charsets.UTF_8)))
        val completed = """{"syncCompleted":{"id":"00112233-4455-6677-8899-AABBCCDDEEFF","succeeded":true}}"""
        assertEquals(WireMessage.Completed(id, true), SyncCodec.decodeMessage(completed.toByteArray()))
        assertEquals(JsonParser.parseString(completed), JsonParser.parseString(SyncCodec.encodeMessage(WireMessage.Completed(id, true)).toString(Charsets.UTF_8)))
        val connection = identity(1).connection(identity(2).profileId)
        val json = JsonParser.parseString(SyncCodec.encodeMessage(WireMessage.Connection(connection)).toString(Charsets.UTF_8)).asJsonObject
        assertTrue(json.getAsJsonObject("connection").has("_0"))
        assertArrayEquals(connection.signature, (SyncCodec.decodeMessage(SyncCodec.encodeMessage(WireMessage.Connection(connection))) as WireMessage.Connection).connection.signature)
    }

    @Test fun peerDatesUseTheFoundationEpochWhileDiagnosticsUseUnixMilliseconds() {
        val alice = identity(1)
        val pictures = listOf(image, byteArrayOf(4, 5, 6))
        val post = alice.post("Hello", pictures, testTime)
        val comment = alice.comment(post.id, "Comment", testTime)
        val deletion = alice.deletion(post, testTime)
        val bundle = SyncBundle(profiles = listOf(alice.profile()), posts = listOf(post),
            images = post.images.zip(pictures).map { SyncImage(it.first.id, it.second) }, comments = listOf(comment), deletions = listOf(deletion))
        val wire = JsonParser.parseString(SyncCodec.encodeMessage(WireMessage.Content(id, SyncGraph(), bundle)).toString(Charsets.UTF_8)).asJsonObject
        val encodedBundle = wire.getAsJsonObject("syncContent").getAsJsonObject("bundle")
        assertEquals(821_692_800.123, encodedBundle.getAsJsonArray("posts")[0].asJsonObject.get("createdAt").asDouble, 0.000001)
        assertEquals(821_692_800.123, encodedBundle.getAsJsonArray("deletions")[0].asJsonObject.get("deletedAt").asDouble, 0.000001)
        val decoded = (SyncCodec.decodeMessage(SyncCodec.encodeMessage(WireMessage.Content(id, SyncGraph(), bundle))) as WireMessage.Content).bundle
        assertEquals(testTime, decoded.posts.single().createdAt)
        assertEquals(testTime, decoded.comments.single().createdAt)
        assertEquals(testTime, decoded.deletions.single().deletedAt)
        assertEquals(post.images.map { it.id }, decoded.posts.single().images.map { it.id })
        assertTrue(verifyPost(decoded.posts.single(), decoded.profiles.single(), decoded.images.associate { it.id to it.data }))
        assertTrue(verifyComment(decoded.comments.single(), decoded.profiles.single()))
        assertTrue(verifyDeletion(decoded.deletions.single(), decoded.profiles.single()))
        val diagnostic = SyncCodec.encodeBundle(bundle)
        assertEquals(testTime, diagnostic.getAsJsonArray("posts")[0].asJsonObject.get("createdAt").asLong)
        assertEquals(testTime, SyncCodec.decodeBundle(diagnostic).posts.single().createdAt)
    }

    @Test fun malformedWireTypesAndUnknownMessagesAreRejected() {
        val malformed = listOf(
            """{"syncCompleted":{"id":"00112233-4455-6677-8899-AABBCCDDEEFF","succeeded":"true"}}""",
            """{"unknown":{}}""", """{"proof":{"signature":[1,2,3]}}""",
            """{"proof":{"signature":"not base64!"}}""", """[]""",
        )
        for (json in malformed) assertThrows(Exception::class.java) { SyncCodec.decodeMessage(json.toByteArray()) }
        assertThrows(Exception::class.java) { SyncCodec.decodeMessage(byteArrayOf(0xff.toByte())) }
        val inventory = SyncCodec.encodeInventory(SyncInventory())
        inventory.getAsJsonArray("images").add(id.wireId())
        assertThrows(Exception::class.java) { SyncCodec.decodeInventory(inventory) }
    }
}
