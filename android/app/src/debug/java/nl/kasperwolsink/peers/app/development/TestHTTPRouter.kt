package nl.kasperwolsink.peers.app.development

import android.util.Log
import com.google.gson.GsonBuilder
import com.google.gson.JsonElement
import com.google.gson.JsonObject
import com.google.gson.Strictness
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.util.Base64
import nl.kasperwolsink.peers.application.api.PeersApplication
import nl.kasperwolsink.peers.application.api.ProfileAlreadyExists
import nl.kasperwolsink.peers.application.api.ProfileState
import nl.kasperwolsink.peers.application.domain.PostVisibility
import nl.kasperwolsink.peers.application.domain.Profile

internal class HTTPFailure(val status: Int, val code: String, override val message: String) : Exception(message)
internal data class HTTPRequest(val method: String, val path: String, val headers: Map<String, String>, val body: ByteArray)
internal data class HTTPResponse(val status: Int, val body: Any, val headers: Map<String, String> = emptyMap())

internal class TestHTTPRouter(private val application: PeersApplication, private val runID: String) {
    private val gson = GsonBuilder().setStrictness(Strictness.STRICT).create()
    fun encode(response: HTTPResponse): ByteArray = gson.toJson(response.body).toByteArray(Charsets.UTF_8)
    fun failure(error: HTTPFailure) = HTTPResponse(error.status,
        mapOf("error" to mapOf("code" to error.code, "message" to error.message)))

    fun handle(request: HTTPRequest): HTTPResponse = try {
        val methods = when (request.path) {
            "/health" -> listOf("GET")
            "/profile" -> listOf("GET", "POST")
            else -> throw HTTPFailure(404, "not_found", "No endpoint exists at this path.")
        }
        if (request.method !in methods) {
            failure(HTTPFailure(405, "method_not_allowed", "Unsupported method for this endpoint."))
                .copy(headers = mapOf("Allow" to methods.joinToString(", ")))
        } else when {
            request.path == "/health" -> health()
            request.method == "GET" -> {
                requireAvailable()
                val profile = application.currentProfile
                    ?: throw HTTPFailure(409, "profile_required", "Create a profile first.")
                HTTPResponse(200, mapOf("profile" to dto(profile)))
            }
            else -> createProfile(request)
        }
    } catch (error: HTTPFailure) {
        failure(error)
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
            "profileState" to name, "peerTransport" to "disabled")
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
        if (request.headers["content-type"]?.substringBefore(';')?.trim()?.lowercase() != "application/json") {
            throw HTTPFailure(415, "json_required", "Use Content-Type: application/json.")
        }
        val input = try {
            val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(request.body)).toString()
            val json = gson.fromJson(text, JsonElement::class.java)
            require(json != null && json.isJsonObject)
            val fields = json.asJsonObject
            val username = fields.string("username", required = true)!!
            val name = fields.string("name", required = true)!!
            val bio = fields.string("bio") ?: ""
            val visibility = fields.get("postVisibility")?.takeUnless { it.isJsonNull }?.let {
                require(it.isJsonPrimitive && it.asJsonPrimitive.isNumber)
                PostVisibility.fromValue(it.asBigDecimal.intValueExact())
            } ?: PostVisibility.FRIENDS
            val image = fields.string("imageBase64")?.let {
                require(it.length % 4 == 0 && it.matches(Regex("[A-Za-z0-9+/]*={0,2}")))
                Base64.getDecoder().decode(it)
            }
            ProfileInput(username, name, bio, visibility, image)
        } catch (error: Exception) {
            throw HTTPFailure(400, "invalid_json", "Invalid JSON fields, visibility value, or base64 data.")
        }
        val profile = try {
            application.createProfile(input.username, input.name, input.bio, input.visibility, input.image)
        } catch (error: ProfileAlreadyExists) {
            throw HTTPFailure(409, "profile_exists", error.message!!)
        } catch (error: Exception) {
            Log.e("Peers", "Profile creation failed", error)
            throw HTTPFailure(500, "profile_creation_failed", error.message ?: "The application could not create the profile.")
        }
        return HTTPResponse(201, mapOf("profile" to dto(profile)))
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
