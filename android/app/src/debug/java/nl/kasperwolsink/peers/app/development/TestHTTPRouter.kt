package nl.kasperwolsink.peers.app.development

import nl.kasperwolsink.peers.application.sync.*
import android.util.Log
import com.google.gson.GsonBuilder
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.Strictness
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.util.Base64
import nl.kasperwolsink.peers.application.api.FeedSort
import nl.kasperwolsink.peers.application.api.PeersApplication
import nl.kasperwolsink.peers.application.api.ProfileAlreadyExists
import nl.kasperwolsink.peers.application.api.ProfileState
import nl.kasperwolsink.peers.application.domain.InvalidImage
import nl.kasperwolsink.peers.application.domain.ImagePolicy
import nl.kasperwolsink.peers.application.domain.PostVisibility
import nl.kasperwolsink.peers.application.domain.Profile
import nl.kasperwolsink.peers.application.domain.Post
import nl.kasperwolsink.peers.application.domain.PostImage
import nl.kasperwolsink.peers.application.domain.MAX_POST_IMAGES
import nl.kasperwolsink.peers.application.domain.Comment
import nl.kasperwolsink.peers.application.domain.Like
import nl.kasperwolsink.peers.application.domain.DeletionTombstone
import nl.kasperwolsink.peers.application.api.ContentRejected
import nl.kasperwolsink.peers.application.api.ContentRejection
import java.util.UUID
import java.util.Locale

internal class HTTPFailure(val status: Int, val code: String, override val message: String) : Exception(message)
internal data class HTTPRequest(val method: String, val path: String, val headers: Map<String, String>, val body: ByteArray)
internal data class HTTPResponse(val status: Int, val body: Any, val headers: Map<String, String> = emptyMap())

internal class TestHTTPRouter(
    private val application: PeersApplication,
    private val runID: String,
    private val feedFailure: java.io.File,
    private val peerTransport: String = "disabled",
) {
    private val gson = GsonBuilder().setStrictness(Strictness.STRICT).create()
    fun encode(response: HTTPResponse): ByteArray = gson.toJson(response.body).toByteArray(Charsets.UTF_8)
    fun failure(error: HTTPFailure) = HTTPResponse(error.status,
        mapOf("error" to mapOf("code" to error.code, "message" to error.message)))

    fun handle(request: HTTPRequest): HTTPResponse = try {
        val methods = when (request.path) {
            "/health" -> listOf("GET")
            "/profile" -> listOf("GET", "POST")
            "/profile/visibility" -> listOf("POST")
            "/feed", "/test/storage", "/peers", "/test/sync/inventory", "/test/sync/events" -> listOf("GET")
            "/peers/connect", "/peers/respond", "/sync", "/test/sync/export", "/test/sync/import", "/posts", "/test/feed", "/test/activity", "/test/posts", "/posts/delete", "/comments", "/comments/delete", "/likes/toggle", "/test/images" -> listOf("POST")
            else -> throw HTTPFailure(404, "not_found", "No endpoint exists at this path.")
        }
        if (request.method !in methods) {
            failure(HTTPFailure(405, "method_not_allowed", "Unsupported method for this endpoint."))
                .copy(headers = mapOf("Allow" to methods.joinToString(", ")))
        } else when {
            request.path == "/health" -> health()
            request.path == "/test/sync/events" -> HTTPResponse(200, application.syncEventSnapshot())
            request.path == "/profile" && request.method == "GET" -> {
                requireAvailable()
                val profile = application.currentProfile
                    ?: throw HTTPFailure(409, "profile_required", "Create a profile first.")
                HTTPResponse(200, mapOf("profile" to dto(profile)))
            }
            request.path == "/profile" -> createProfile(request)
            else -> content(request)
        }
    } catch (error: HTTPFailure) {
        failure(error)
    } catch (error: nl.kasperwolsink.peers.application.domain.InvalidImage) {
        failure(HTTPFailure(400, "invalid_image", error.message!!))
    } catch (error: ContentRejected) {
        val (status, code) = when (error.reason) {
            ContentRejection.NOT_FOUND -> 404 to "not_found"
            ContentRejection.NOT_AUTHOR -> 409 to "not_author"
            ContentRejection.INVALID_PROFILE -> 400 to "invalid_profile"
            ContentRejection.INVALID_DESCRIPTION -> 400 to "invalid_description"
            ContentRejection.INVALID_COMMENT -> 400 to "invalid_comment"
        }
        failure(HTTPFailure(status, code, error.message ?: "Content operation rejected."))
    } catch (error: Exception) {
        Log.e("Peers", "HTTP application operation failed", error)
        failure(HTTPFailure(500, "internal_error", "Could not complete the application operation."))
    }

    private fun health(): HTTPResponse {
        val state = application.profileState.value
        val ready = state is ProfileState.Ready || state is ProfileState.NeedsProfile
        val name = when (state) {
            ProfileState.Loading -> "loading"
            is ProfileState.NeedsProfile -> "needsProfile"
            is ProfileState.Ready -> "ready"
            is ProfileState.Failed -> "failed"
        }
        val body = mutableMapOf<String, Any>("apiVersion" to 1, "runID" to runID, "ready" to ready,
            "profileState" to name, "peerTransport" to peerTransport)
        val error = when (state) {
            is ProfileState.NeedsProfile -> state.error
            is ProfileState.Failed -> state.error
            else -> null
        }
        if (error != null) body["error"] = error
        return HTTPResponse(if (ready) 200 else 503, body)
    }

    private fun requireAvailable() {
        when (val state = application.profileState.value) {
            ProfileState.Loading -> throw HTTPFailure(503, "not_ready", "The application is loading.")
            is ProfileState.Failed -> throw HTTPFailure(503, "application_failed", state.error)
            else -> Unit
        }
    }

    private fun createProfile(request: HTTPRequest): HTTPResponse {
        requireAvailable()
        if (application.currentProfile != null) throw HTTPFailure(409, "profile_exists", "This instance already has a profile.")
        val input = decode(request) { fields ->
            val username = fields.string("username", required = true)!!
            val name = fields.string("name", required = true)!!
            val bio = fields.string("bio") ?: ""
            val visibility = fields.postVisibility() ?: PostVisibility.NEW_PROFILE_DEFAULT
            val rawImage = fields.image(required = false)
            val image = rawImage?.let {
                ImagePolicy.prepare(it, ImagePolicy.Frame.PROFILE, fields.get("imageCrop").crop())
            }
            ProfileInput(username, name, bio, visibility, image)
        }
        val profile = try {
            application.createProfile(input.username, input.name, input.bio, input.visibility, input.image)
        } catch (error: nl.kasperwolsink.peers.application.domain.InvalidImage) {
            throw error
        } catch (error: ContentRejected) {
            throw error
        } catch (error: ProfileAlreadyExists) {
            throw HTTPFailure(409, "profile_exists", error.message!!)
        } catch (error: Exception) {
            Log.e("Peers", "Profile creation failed", error)
            throw HTTPFailure(500, "profile_creation_failed", error.message ?: "The application could not create the profile.")
        }
        return HTTPResponse(201, mapOf("profile" to dto(profile)))
    }

    private fun content(request: HTTPRequest): HTTPResponse {
        requireAvailable()
        if (application.currentProfile == null) throw HTTPFailure(409, "profile_required", "Create a profile first.")
        return try {
            when (request.path) {
                "/peers" -> {
                    val state = application.peerState.value
                    val body = mutableMapOf<String, Any>("peers" to state.peers.map { peer ->
                        mutableMapOf<String, Any>("endpointId" to peer.endpointId, "profileId" to peer.profileId,
                            "username" to peer.username, "status" to peer.status.value).apply {
                            peer.error?.let { put("error", it) }
                            application.lastSyncDate(peer.profileId)?.let { put("lastSyncAt", it) }
                        }
                    })
                    state.incomingRequest?.let { body["incomingRequest"] = it }
                    state.error?.let { body["error"] = it }
                    HTTPResponse(200, body)
                }
                "/peers/connect" -> {
                    val endpoint = decode(request) { it.string("endpointId", true)!! }
                    synchronized(application) {
                        val peer = application.peerState.value.peers.firstOrNull { it.endpointId == endpoint }
                            ?: throw HTTPFailure(404, "peer_not_found", "Peer not found.")
                        if (peer.status in listOf(PeerStatus.REQUESTING, PeerStatus.AUTHENTICATING, PeerStatus.SYNCING))
                            throw HTTPFailure(409, "peer_busy", "Peer is busy.")
                        application.requestNearbyConnection(endpoint)
                    }
                    HTTPResponse(202, mapOf("accepted" to true))
                }
                "/peers/respond" -> {
                    val (endpoint, accept) = decode(request) {
                        val value = it.get("accept")
                        require(value != null && value.isJsonPrimitive && value.asJsonPrimitive.isBoolean)
                        it.string("endpointId", true)!! to value.asBoolean
                    }
                    synchronized(application) {
                        if (application.peerState.value.incomingRequest?.endpointId != endpoint)
                            throw HTTPFailure(409, "request_not_found", "No matching request.")
                        application.respondToNearbyRequest(accept)
                    }
                    HTTPResponse(202, mapOf("accepted" to true))
                }
                "/profile/visibility" -> {
                    val visibility = decode(request) { requireNotNull(it.postVisibility()) }
                    application.updatePostVisibility(visibility)
                    HTTPResponse(200, mapOf("profile" to dto(checkNotNull(application.currentProfile))))
                }
                "/sync" -> {
                    decode(request) { Unit }; application.requestSync()
                    HTTPResponse(202, mapOf("accepted" to true))
                }
                "/test/sync/inventory" -> HTTPResponse(200, SyncCodec.encodeInventory(application.syncInventory()))
                "/test/sync/export" -> {
                    val (recipient, inventory) = decode(request) {
                        it.string("recipientId", true)!! to (it.get("inventory")?.takeUnless { it.isJsonNull }
                            ?.let(SyncCodec::decodeInventory) ?: SyncInventory())
                    }
                    HTTPResponse(200, SyncCodec.encodeBundle(application.exportSyncBundle(recipient, inventory)))
                }
                "/test/sync/import" -> {
                    val bundle = decode(request) { SyncCodec.decodeBundle(it) }
                    if (!application.importSyncBundle(bundle)) throw HTTPFailure(500, "sync_failed", "Could not apply bundle.")
                    HTTPResponse(200, mapOf("applied" to true))
                }
                "/test/activity" -> {
                    when (decode(request) { it.string("action", true)!! }) {
                        "snapshot" -> Unit
                        "visit" -> application.markActivitySeen(application.activity.value.latest)
                        "feed" -> application.closePostBatch()
                        else -> throw HTTPFailure(400, "invalid_json", "Unknown activity action.")
                    }
                    val snapshot = application.activity.value
                    HTTPResponse(200, mapOf("unseen" to snapshot.unseen, "items" to snapshot.items.map {
                        mapOf("kind" to it.latest.kind, "count" to it.count)
                    }))
                }
                "/test/feed" -> {
                    val (action, batch) = decode(request) { it.string("action", true)!! to it.string("batchId") }
                    when (action) {
                        "snapshot" -> Unit
                        "failNextRead" -> feedFailure.createNewFile()
                        "retry" -> application.retryFeed()
                        "dismiss" -> application.dismissFeedFailure()
                        "more" -> application.more()
                        "moreGroups" -> application.more(grouped = true)
                        "expand", "collapse" -> {
                            val group = application.contentState.value.groups.values.firstOrNull { it.batch.id == batch }
                                ?: throw HTTPFailure(400, "invalid_json", "Unknown batch.")
                            application.expandBatch(group.batch.id, if (action == "collapse") 3 else group.rows.size + 10)
                        }
                        "reading" -> application.trackReading(true)
                        "top" -> application.trackReading(false)
                        "showNew" -> application.showNewPosts()
                        "received" -> application.sortFeed(FeedSort.RECEIVED)
                        "created" -> application.sortFeed(FeedSort.CREATED)
                        else -> throw HTTPFailure(400, "invalid_json", "Unknown feed action.")
                    }
                    synchronized(application) {
                        val state = application.contentState.value
                        val rows = application.feedSnapshot()
                        check(rows.map { it.post.id } == state.posts.map { it.id })
                        HTTPResponse(200, mapOf("sort" to state.sort.name.lowercase(),
                            "hasNewPosts" to state.hasNewPosts,
                            "canRetry" to (state.feedFailure != null),
                            "timeline" to state.timeline.map { post ->
                                val group = state.groups[post.id]
                                mapOf("id" to post.id.dto(), "batchId" to (group?.batch?.id ?: ""),
                                    "count" to (group?.count ?: 1), "thumbnails" to group?.thumbnails.orEmpty().size)
                            },
                            "posts" to rows.map {
                                val id = it.post.id
                                mapOf("id" to id.dto(), "batchId" to (it.batch?.id ?: ""), "createdAt" to it.post.createdAt, "receivedAt" to it.receivedAt,
                                    "likeCount" to (state.likeCounts[id] ?: 0),
                                    "commentCount" to state.commentsByPost[id].orEmpty().size)
                            }))
                    }
                }
                "/feed" -> {
                    application.reloadContent()
                    val state = application.contentState.value
                    HTTPResponse(200, mapOf("posts" to state.posts.map(::feedDto)))
                }
                "/posts", "/test/posts" -> {
                    val (description, images, time) = decode(request) { fields ->
                        val description = fields.string("description", required = true)!!
                        val values = fields.get("imagesBase64")
                        require(values != null && values.isJsonArray && values.asJsonArray.size() in 1..MAX_POST_IMAGES)
                        val createdAt = if (request.path == "/test/posts") {
                            val timestamp = fields.getAsJsonPrimitive("createdAt")
                            require(timestamp.isNumber)
                            timestamp.asBigDecimal.longValueExact()
                        } else null
                        val decoded = values.asJsonArray.map { value ->
                            val item = JsonObject().apply { add("imageBase64", value) }
                            item.image()!!
                        }
                        val crops = fields.get("imageCrops")
                        if (crops == null || !crops.isJsonArray || crops.asJsonArray.size() != decoded.size) {
                            throw InvalidImage()
                        }
                        val parsedCrops = crops.asJsonArray.map { it.crop() }
                        val pictures = decoded.mapIndexed { index, data ->
                            ImagePolicy.prepare(data, ImagePolicy.Frame.POST, parsedCrops[index])
                        }
                        Triple(description, pictures, createdAt)
                    }
                    val post = application.createPost(description, images, time)
                    HTTPResponse(201, mapOf("post" to feedDto(post)))
                }
                "/comments" -> {
                    val (postId, body) = decode(request) { it.uuid("postId") to it.string("body", required = true)!! }
                    HTTPResponse(201, mapOf("comment" to dto(application.addComment(postId, body))))
                }
                "/posts/delete" -> {
                    val id = decode(request) { it.uuid("id") }
                    application.deletePost(id)
                    HTTPResponse(200, mapOf("deleted" to true))
                }
                "/comments/delete" -> {
                    val id = decode(request) { it.uuid("id") }
                    application.deleteComment(id)
                    HTTPResponse(200, mapOf("deleted" to true))
                }
                "/likes/toggle" -> {
                    val (id, commentId) = decode(request) {
                        it.uuid("id") to if (it.has("commentId")) it.uuid("commentId") else null
                    }
                    HTTPResponse(200, mapOf("liked" to application.toggleLike(id, commentId)))
                }
                "/test/images" -> {
                    val image = decode(request) {
                        PostImage(Base64.getDecoder().decode(it.string("hash", true)!!)).also { require(it.hash.size == 32) }
                    }
                    HTTPResponse(200, mapOf("exists" to application.imageExists(image)))
                }
                "/test/storage" -> {
                    val state = application.storageSnapshot()
                    HTTPResponse(200, mapOf("posts" to state.posts.map(::signedDto),
                        "comments" to state.comments.map { dto(it) }, "likes" to state.likes.map { dto(it) },
                        "deletions" to state.deletions.map { dto(it) }, "validDeletionSignatures" to state.validDeletionSignatures))
                }
                else -> throw HTTPFailure(404, "not_found", "No endpoint exists at this path.")
            }
        } catch (error: HTTPFailure) {
            throw error
        } catch (error: ContentRejected) {
            throw error
        } catch (error: nl.kasperwolsink.peers.application.domain.InvalidImage) {
            throw error
        } catch (error: Exception) {
            Log.e("Peers", "Content operation failed", error)
            val code = if (request.path == "/posts") "post_creation_failed" else "application_error"
            throw HTTPFailure(500, code, error.message ?: "Could not complete the application operation.")
        }
    }

    private fun JsonObject.postVisibility() = get("postVisibility")?.takeUnless { it.isJsonNull }?.let {
        require(it.isJsonPrimitive && it.asJsonPrimitive.isNumber)
        PostVisibility.fromValue(it.asBigDecimal.intValueExact())
    }

    private fun <T> decode(request: HTTPRequest, fields: (JsonObject) -> T): T {
        if (request.headers["content-type"]?.substringBefore(';')?.trim()?.lowercase() != "application/json") {
            throw HTTPFailure(415, "json_required", "Use Content-Type: application/json.")
        }
        return try {
            val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(request.body)).toString()
            val json = gson.fromJson(text, JsonElement::class.java)
            require(json != null && json.isJsonObject)
            fields(json.asJsonObject)
        } catch (error: InvalidImage) {
            throw error
        } catch (_: Exception) {
            throw HTTPFailure(400, "invalid_json", "Invalid JSON fields, visibility value, or base64 data.")
        }
    }

    private fun UUID.dto() = toString().uppercase(Locale.ROOT)
    private fun ByteArray.base64() = Base64.getEncoder().encodeToString(this)
    private fun feedDto(post: Post) = dto(post, post.images.mapNotNull { image ->
        application.image(image)?.let { image to it }
    }.toMap())

    private fun dto(post: Post, data: Map<PostImage, ByteArray>): Map<String, Any> = with(post) {
        mapOf("id" to id.dto(), "posterId" to posterId, "description" to description,
            "postVisibility" to postVisibility.value,
            "images" to images.map { image -> mutableMapOf<String, Any>("hash" to image.hash.base64()).apply {
                data[image]?.let { put("imageBase64", it.base64()) }
            } }, "createdAt" to createdAt)
    }
    private fun signedDto(post: Post): Map<String, Any> = dto(post, emptyMap()) + mapOf(
        "formatVersion" to post.formatVersion, "signature" to post.signature.base64())
    private fun dto(comment: Comment) = with(comment) {
        mapOf("id" to id.dto(), "postId" to postId.dto(), "authorId" to authorId, "body" to body,
            "createdAt" to createdAt, "formatVersion" to formatVersion, "signature" to signature.base64())
    }
    private fun dto(like: Like) = with(like) {
        mapOf("postId" to postId.dto(), "profileId" to profileId, "isLiked" to isLiked,
            "sequence" to sequence, "formatVersion" to formatVersion, "signature" to signature.base64()) +
            (commentId?.let { mapOf("commentId" to it.dto()) } ?: emptyMap())
    }
    private fun dto(deletion: DeletionTombstone) = with(deletion) {
        mapOf("entityKind" to entityKind.value, "entityId" to entityId.dto(), "authorId" to authorId,
            "deletedAt" to deletedAt, "sequence" to sequence, "formatVersion" to formatVersion,
            "signature" to signature.base64())
    }

    private fun JsonObject.uuid(key: String): UUID {
        val text = string(key, required = true)!!
        require(text.matches(Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")))
        return UUID.fromString(text)
    }
    private fun JsonObject.image(required: Boolean = true): ByteArray? = string("imageBase64", required)?.let {
        require(it.length % 4 == 0 && it.matches(Regex("[A-Za-z0-9+/]*={0,2}")))
        Base64.getDecoder().decode(it)
    }

    private fun JsonElement?.crop(): ImagePolicy.Crop {
        if (this == null || !isJsonObject) throw InvalidImage()
        val fields = asJsonObject
        fun number(key: String): Float {
            val value = fields.get(key)
            if (value == null || !value.isJsonPrimitive || !value.asJsonPrimitive.isNumber) throw InvalidImage()
            return try { value.asFloat } catch (_: NumberFormatException) { throw InvalidImage() }
        }
        return ImagePolicy.Crop(number("left"), number("top"), number("width"), number("height"))
    }

    private fun dto(profile: Profile) = with(profile) {
        mapOf("id" to id, "username" to username, "name" to name, "bio" to bio, "postVisibility" to postVisibility.value)
    }
    private fun JsonObject.string(key: String, required: Boolean = false): String? {
        val value = get(key)
        if (value == null || value.isJsonNull) { require(!required); return null }
        require(value.isJsonPrimitive && value.asJsonPrimitive.isString)
        return value.asString
    }
    private data class ProfileInput(val username: String, val name: String, val bio: String,
        val visibility: PostVisibility, val image: ByteArray?)
}
