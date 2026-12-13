package nl.kasperwolsink.peers.application.sync

import com.google.gson.*
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.util.Base64
import java.util.UUID
import kotlin.math.roundToLong
import nl.kasperwolsink.peers.application.domain.*

data class Announcement(val username: String, val profileId: String, val protocolVersion: Int)
data class TransportPacket(val transferId: UUID, val index: Int, val count: Int, val data: ByteArray)
sealed interface WireMessage {
    data class Identity(val profile: Profile, val challenge: ByteArray) : WireMessage
    data class Proof(val signature: ByteArray) : WireMessage
    data class Connection(val connection: ProfileConnection) : WireMessage
    data class Inventory(val id: UUID, val inventory: SyncInventory) : WireMessage
    data class GraphResponse(val id: UUID, val graph: SyncGraph, val inventory: SyncInventory) : WireMessage
    data class GraphComplete(val id: UUID, val graph: SyncGraph) : WireMessage
    data class ContentInventory(val id: UUID, val inventory: SyncInventory) : WireMessage
    data class Content(val id: UUID, val bundle: SyncBundle) : WireMessage
    data class Bundle(val id: UUID, val bundle: SyncBundle?, val requestSucceeded: Boolean) : WireMessage
    data class Completed(val id: UUID, val succeeded: Boolean) : WireMessage
}

enum class SyncDateEncoding { FOUNDATION_REFERENCE_SECONDS, UNIX_MILLISECONDS }

/** Explicit Swift Codable representation: enum case objects, base64 Data, numeric
 * visibility, and alternating UUID/Data arrays for UUID-keyed dictionaries.
 * Peer messages use Foundation's default 2001 epoch; HTTP diagnostics use Unix ms.
 */
object SyncCodec {
    private val gson = GsonBuilder().setStrictness(Strictness.STRICT).create()
    private const val referenceEpoch = 978_307_200_000L
    private fun obj(vararg fields: Pair<String, JsonElement>): JsonObject = JsonObject().apply {
        for ((key, value) in fields) add(key, value)
    }
    private fun text(value: String) = JsonPrimitive(value)
    private fun number(value: Number) = JsonPrimitive(value)
    private fun bool(value: Boolean) = JsonPrimitive(value)
    private fun uuid(value: UUID) = text(value.wireId())
    private fun bytes(value: ByteArray) = text(Base64.getEncoder().encodeToString(value))
    private fun <T> array(values: Iterable<T>, encode: (T) -> JsonElement) = JsonArray().apply { values.forEach { add(encode(it)) } }
    private fun versions(values: Map<String, Long>) = JsonObject().apply { values.forEach { (key, value) -> add(key, number(value)) } }
    private fun date(value: Long, mode: SyncDateEncoding): JsonElement = when (mode) {
        SyncDateEncoding.FOUNDATION_REFERENCE_SECONDS -> number((value - referenceEpoch).toDouble() / 1000.0)
        SyncDateEncoding.UNIX_MILLISECONDS -> number(value)
    }
    private fun JsonElement.objectValue(): JsonObject { require(isJsonObject); return asJsonObject }
    private fun JsonElement.arrayValue(): JsonArray { require(isJsonArray); return asJsonArray }
    private fun JsonElement.stringValue(): String { require(isJsonPrimitive && asJsonPrimitive.isString); return asString }
    private fun JsonElement.longValue(): Long { require(isJsonPrimitive && asJsonPrimitive.isNumber); return asBigDecimal.longValueExact() }
    private fun JsonElement.intValue(): Int = Math.toIntExact(longValue())
    private fun JsonElement.booleanValue(): Boolean { require(isJsonPrimitive && asJsonPrimitive.isBoolean); return asBoolean }
    private fun JsonElement.uuidValue(): UUID {
        val value = stringValue()
        require(value.matches(Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")))
        return UUID.fromString(value)
    }
    private fun JsonElement.bytesValue(): ByteArray {
        val value = stringValue()
        require(value.length % 4 == 0 && value.matches(Regex("[A-Za-z0-9+/]*={0,2}")))
        return Base64.getDecoder().decode(value)
    }
    private fun JsonElement.dateValue(mode: SyncDateEncoding): Long {
        require(isJsonPrimitive && asJsonPrimitive.isNumber)
        val time = when (mode) {
            SyncDateEncoding.FOUNDATION_REFERENCE_SECONDS -> asDouble * 1000 + referenceEpoch
            SyncDateEncoding.UNIX_MILLISECONDS -> asDouble
        }
        require(time.isFinite() && time > -1e15 && time < 1e15)
        // Swift rounds halfway away from zero when constructing signed date payloads.
        return if (time < 0) -(-time).roundToLong() else time.roundToLong()
    }
    private fun JsonObject.field(key: String): JsonElement = requireNotNull(get(key)) { "Missing $key." }
    private fun JsonObject.versionMap(key: String): Map<String, Long> = field(key).objectValue().entrySet().associate {
        it.key to it.value.longValue().also { value -> require(value >= 0) }
    }
    private fun <T> JsonObject.list(key: String, decode: (JsonElement) -> T): List<T> = field(key).arrayValue().map(decode)
    private fun encode(value: JsonElement) = gson.toJson(value).toByteArray(Charsets.UTF_8)
    private fun parse(value: ByteArray): JsonObject {
        val utf8 = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(value)).toString()
        return gson.fromJson(utf8, JsonElement::class.java).objectValue()
    }

    fun encodeAnnouncement(value: Announcement): ByteArray = encode(obj("username" to text(value.username),
        "profileId" to text(value.profileId), "protocolVersion" to number(value.protocolVersion)))
    fun decodeAnnouncement(value: ByteArray): Announcement = parse(value).let {
        Announcement(it.field("username").stringValue(), it.field("profileId").stringValue(), it.field("protocolVersion").intValue())
    }
    fun encodePacket(value: TransportPacket): ByteArray = encode(obj("transferId" to uuid(value.transferId),
        "index" to number(value.index), "count" to number(value.count), "data" to bytes(value.data)))
    fun decodePacket(value: ByteArray): TransportPacket = parse(value).let {
        TransportPacket(it.field("transferId").uuidValue(), it.field("index").intValue(), it.field("count").intValue(), it.field("data").bytesValue())
    }

    fun encodeProfile(value: Profile): JsonObject = with(value) { obj("id" to text(id), "publicKey" to bytes(publicKey),
        "username" to text(username), "name" to text(name), "bio" to text(bio), "postVisibility" to number(postVisibility.value),
        "connectionCount" to number(connectionCount), "revision" to number(revision), "formatVersion" to number(formatVersion),
        "signature" to bytes(signature)) }
    private fun decodeProfile(value: JsonElement): Profile = value.objectValue().let {
        Profile(it.field("id").stringValue(), it.field("publicKey").bytesValue(), it.field("username").stringValue(),
            it.field("name").stringValue(), it.field("bio").stringValue(), PostVisibility.fromValue(it.field("postVisibility").intValue()),
            it.get("connectionCount")?.takeUnless { it.isJsonNull }?.intValue() ?: 0,
            it.field("revision").longValue().also { require(it >= 0) },
            it.field("formatVersion").intValue(), it.field("signature").bytesValue())
    }
    private fun encodeConnection(value: ProfileConnection): JsonObject = with(value) { obj("profileId" to text(profileId),
        "connectedProfileId" to text(connectedProfileId), "isConnected" to bool(isConnected), "sequence" to number(sequence),
        "formatVersion" to number(formatVersion), "signature" to bytes(signature)) }
    private fun decodeConnection(value: JsonElement): ProfileConnection = value.objectValue().let {
        ProfileConnection(it.field("profileId").stringValue(), it.field("connectedProfileId").stringValue(),
            it.field("isConnected").booleanValue(), it.field("sequence").longValue().also { require(it >= 0) },
            it.field("formatVersion").intValue(), it.field("signature").bytesValue())
    }
    private fun encodePhoto(value: ProfilePhoto): JsonObject = with(value) { obj("profileId" to text(profileId),
        "imageHash" to bytes(imageHash), "revision" to number(revision), "formatVersion" to number(formatVersion), "signature" to bytes(signature)) }
    private fun decodePhoto(value: JsonElement): ProfilePhoto = value.objectValue().let {
        ProfilePhoto(it.field("profileId").stringValue(), it.field("imageHash").bytesValue(),
            it.field("revision").longValue().also { require(it >= 0) }, it.field("formatVersion").intValue(), it.field("signature").bytesValue())
    }
    private fun encodePost(value: Post, mode: SyncDateEncoding): JsonObject = with(value) { obj("id" to uuid(id),
        "posterId" to text(posterId), "description" to text(description), "images" to array(images) { obj("hash" to bytes(it.hash)) },
        "createdAt" to date(createdAt, mode), "formatVersion" to number(formatVersion), "signature" to bytes(signature)) }
    private fun decodePost(value: JsonElement, mode: SyncDateEncoding): Post = value.objectValue().let {
        Post(it.field("id").uuidValue(), it.field("posterId").stringValue(), it.field("description").stringValue(),
            it.list("images") { PostImage(it.objectValue().field("hash").bytesValue()) }, it.field("createdAt").dateValue(mode),
            it.field("formatVersion").intValue(), it.field("signature").bytesValue())
    }
    private fun encodeComment(value: Comment, mode: SyncDateEncoding): JsonObject = with(value) { obj("id" to uuid(id),
        "postId" to uuid(postId), "authorId" to text(authorId), "body" to text(body), "createdAt" to date(createdAt, mode),
        "formatVersion" to number(formatVersion), "signature" to bytes(signature)) }
    private fun decodeComment(value: JsonElement, mode: SyncDateEncoding): Comment = value.objectValue().let {
        Comment(it.field("id").uuidValue(), it.field("postId").uuidValue(), it.field("authorId").stringValue(),
            it.field("body").stringValue(), it.field("createdAt").dateValue(mode), it.field("formatVersion").intValue(), it.field("signature").bytesValue())
    }
    private fun encodeLike(value: Like): JsonObject = with(value) { obj("postId" to uuid(postId), "profileId" to text(profileId),
        "isLiked" to bool(isLiked), "sequence" to number(sequence), "formatVersion" to number(formatVersion), "signature" to bytes(signature)) }
    private fun decodeLike(value: JsonElement): Like = value.objectValue().let {
        Like(it.field("postId").uuidValue(), it.field("profileId").stringValue(), it.field("isLiked").booleanValue(),
            it.field("sequence").longValue().also { require(it >= 0) }, it.field("formatVersion").intValue(), it.field("signature").bytesValue())
    }
    private fun encodeDeletion(value: DeletionTombstone, mode: SyncDateEncoding): JsonObject = with(value) { obj(
        "entityKind" to text(entityKind.value), "entityId" to uuid(entityId), "authorId" to text(authorId),
        "deletedAt" to date(deletedAt, mode), "sequence" to number(sequence), "formatVersion" to number(formatVersion), "signature" to bytes(signature)) }
    private fun decodeDeletion(value: JsonElement, mode: SyncDateEncoding): DeletionTombstone = value.objectValue().let {
        val kind = it.field("entityKind").stringValue()
        DeletionTombstone(DeletedEntityKind.entries.single { entity -> entity.value == kind }, it.field("entityId").uuidValue(),
            it.field("authorId").stringValue(), it.field("deletedAt").dateValue(mode), it.field("sequence").longValue().also { require(it >= 0) },
            it.field("formatVersion").intValue(), it.field("signature").bytesValue())
    }
    fun encodeInventory(value: SyncInventory): JsonObject = with(value) {
        obj("profiles" to versions(profiles), "connections" to versions(connections), "posts" to array(posts, ::uuid),
            "images" to array(images) { bytes(it.hash) }, "profilePhotos" to versions(profilePhotos), "likes" to versions(likes),
            "comments" to array(comments, ::uuid), "deletions" to versions(deletions))
    }
    fun decodeInventory(value: JsonElement): SyncInventory = value.objectValue().let {
        SyncInventory(it.versionMap("profiles"), it.versionMap("connections"), it.list("posts") { it.uuidValue() }.toSet(),
            it.list("images") { PostImage(it.bytesValue()) }.toSet(),
            it.versionMap("profilePhotos"), it.versionMap("likes"), it.list("comments") { it.uuidValue() }.toSet(), it.versionMap("deletions"))
    }
    fun encodeGraph(value: SyncGraph): JsonObject = obj("profiles" to array(value.profiles, ::encodeProfile),
        "connections" to array(value.connections, ::encodeConnection))
    fun decodeGraph(value: JsonElement): SyncGraph = value.objectValue().let {
        SyncGraph(it.list("profiles", ::decodeProfile), it.list("connections", ::decodeConnection))
    }
    fun encodeBundle(value: SyncBundle, mode: SyncDateEncoding = SyncDateEncoding.UNIX_MILLISECONDS): JsonObject = with(value) {
        obj("profiles" to array(profiles, ::encodeProfile), "posts" to array(posts) { encodePost(it, mode) },
            "images" to array(images) { obj("hash" to bytes(it.hash), "data" to bytes(it.data)) },
            "profilePhotos" to array(profilePhotos) { obj("photo" to encodePhoto(it.photo), "data" to bytes(it.data)) },
            "likes" to array(likes, ::encodeLike), "comments" to array(comments) { encodeComment(it, mode) },
            "deletions" to array(deletions) { encodeDeletion(it, mode) })
    }
    fun decodeBundle(value: JsonElement, mode: SyncDateEncoding = SyncDateEncoding.UNIX_MILLISECONDS): SyncBundle = value.objectValue().let {
        SyncBundle(it.list("profiles", ::decodeProfile), it.list("posts") { decodePost(it, mode) },
            it.list("images") { it.objectValue().let { SyncImage(it.field("hash").bytesValue(), it.field("data").bytesValue()) } },
            it.list("profilePhotos") { it.objectValue().let { SyncProfilePhoto(decodePhoto(it.field("photo")), it.field("data").bytesValue()) } },
            it.list("likes", ::decodeLike), it.list("comments") { decodeComment(it, mode) }, it.list("deletions") { decodeDeletion(it, mode) })
    }

    fun encodeMessage(value: WireMessage): ByteArray {
        val mode = SyncDateEncoding.FOUNDATION_REFERENCE_SECONDS
        val (name, fields) = when (value) {
            is WireMessage.Identity -> "identity" to obj("profile" to encodeProfile(value.profile), "challenge" to bytes(value.challenge))
            is WireMessage.Proof -> "proof" to obj("signature" to bytes(value.signature))
            is WireMessage.Connection -> "connection" to obj("_0" to encodeConnection(value.connection))
            is WireMessage.Inventory -> "syncInventory" to obj("id" to uuid(value.id), "inventory" to encodeInventory(value.inventory))
            is WireMessage.GraphResponse -> "syncGraphResponse" to obj("id" to uuid(value.id), "graph" to encodeGraph(value.graph), "inventory" to encodeInventory(value.inventory))
            is WireMessage.GraphComplete -> "syncGraphComplete" to obj("id" to uuid(value.id), "graph" to encodeGraph(value.graph))
            is WireMessage.ContentInventory -> "syncContentInventory" to obj("id" to uuid(value.id), "inventory" to encodeInventory(value.inventory))
            is WireMessage.Content -> "syncContent" to obj("id" to uuid(value.id), "bundle" to encodeBundle(value.bundle, mode))
            is WireMessage.Bundle -> "syncBundle" to obj("id" to uuid(value.id), "requestSucceeded" to bool(value.requestSucceeded)).apply {
                value.bundle?.let { add("bundle", encodeBundle(it, mode)) }
            }
            is WireMessage.Completed -> "syncCompleted" to obj("id" to uuid(value.id), "succeeded" to bool(value.succeeded))
        }
        return encode(obj(name to fields))
    }
    fun decodeMessage(value: ByteArray): WireMessage {
        val root = parse(value)
        require(root.size() == 1)
        val entry = root.entrySet().single()
        val fields = entry.value.objectValue()
        val mode = SyncDateEncoding.FOUNDATION_REFERENCE_SECONDS
        fun id() = fields.field("id").uuidValue()
        return when (entry.key) {
            "identity" -> WireMessage.Identity(decodeProfile(fields.field("profile")), fields.field("challenge").bytesValue())
            "proof" -> WireMessage.Proof(fields.field("signature").bytesValue())
            "connection" -> WireMessage.Connection(decodeConnection(fields.field("_0")))
            "syncInventory" -> WireMessage.Inventory(id(), decodeInventory(fields.field("inventory")))
            "syncGraphResponse" -> WireMessage.GraphResponse(id(), decodeGraph(fields.field("graph")), decodeInventory(fields.field("inventory")))
            "syncGraphComplete" -> WireMessage.GraphComplete(id(), decodeGraph(fields.field("graph")))
            "syncContentInventory" -> WireMessage.ContentInventory(id(), decodeInventory(fields.field("inventory")))
            "syncContent" -> WireMessage.Content(id(), decodeBundle(fields.field("bundle"), mode))
            "syncBundle" -> WireMessage.Bundle(id(), fields.get("bundle")?.takeUnless { it.isJsonNull }?.let { decodeBundle(it, mode) }, fields.field("requestSucceeded").booleanValue())
            "syncCompleted" -> WireMessage.Completed(id(), fields.field("succeeded").booleanValue())
            else -> error("Unknown sync message.")
        }
    }
}
