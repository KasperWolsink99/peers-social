package nl.kasperwolsink.peers.app.development

import com.google.gson.GsonBuilder
import com.google.gson.JsonObject
import com.google.gson.Strictness
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.Socket
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.util.Base64
import java.util.UUID
import java.util.concurrent.*
import nl.kasperwolsink.peers.application.sync.*

/** Debug relay adapter; packet contents belong exclusively to the production engine. */
internal class SocketTestTransport(private val host: String, private val port: Int,
    private val token: String, private val endpoint: String) : PeerTransport {
    override var delegate: PeerTransportDelegate? = null
    // Use the application's monitor for callback generation checks as well as engine actions.
    private var callbackMonitor: Any = this
    override fun bindCallbackMonitor(monitor: Any) { callbackMonitor = monitor }
    private val gson = GsonBuilder().setStrictness(Strictness.STRICT).create()
    @Volatile private var session: Session? = null
    private class Session {
        val socket = Socket()
        val writer = ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS, ArrayBlockingQueue<Runnable>(512),
            ThreadFactory { Thread(it, "PeersRelayWriter").apply { isDaemon = true } })
        val timers = ScheduledThreadPoolExecutor(1, ThreadFactory {
            Thread(it, "PeersRelayTimeouts").apply { isDaemon = true }
        }).apply { removeOnCancelPolicy = true }
        val pending = ConcurrentHashMap<String, (Exception?) -> Unit>()
        val deadlines = ConcurrentHashMap<String, ScheduledFuture<*>>()
        val links = ConcurrentHashMap<String, String>()
        val found = mutableSetOf<String>()
        val connected = mutableSetOf<String>()
    }
    private fun callback(s: Session, action: () -> Unit) = synchronized(callbackMonitor) {
        if (session === s) action()
    }
    override fun start(context: ByteArray) {
        stop()
        val s = Session(); session = s
        Thread({
            try {
                s.socket.connect(InetSocketAddress(host, port), 10_000)
                s.socket.tcpNoDelay = true
                s.socket.soTimeout = 10_000
                write(s, frame("register", "version" to 1, "endpoint" to endpoint,
                    "context" to b64(context), "token" to token))
                val registrationDeadline = s.timers.schedule({ runCatching { s.socket.close() } }, 10, TimeUnit.SECONDS)
                val input = DataInputStream(s.socket.getInputStream())
                val first = read(s, input)
                require(first.string("type", true) == "registered")
                val version = first.get("version")
                require(version != null && version.isJsonPrimitive && version.asJsonPrimitive.isNumber &&
                    version.asBigDecimal.intValueExact() == 1)
                registrationDeadline.cancel(false)
                while (session === s) {
                    s.socket.soTimeout = 0 // Idle registered sessions have no timeout.
                    val event = read(s, input)
                    callback(s) { receive(s, event) }
                }
            } catch (error: Exception) { callback(s) { fail(s, error) } }
        }, "PeersRelayReader").apply { isDaemon = true }.start()
    }
    private fun read(s: Session, input: DataInputStream): JsonObject {
        val first = input.readUnsignedByte()
        s.socket.soTimeout = 10_000
        val headerDeadline = s.timers.schedule({ runCatching { s.socket.close() } }, 10, TimeUnit.SECONDS)
        val size = (first shl 24) or (input.readUnsignedByte() shl 16) or
            (input.readUnsignedByte() shl 8) or input.readUnsignedByte()
        headerDeadline.cancel(false)
        require(size in 1..1_048_576)
        val bodyDeadline = s.timers.schedule({ runCatching { s.socket.close() } }, 10, TimeUnit.SECONDS)
        val bytes = ByteArray(size); input.readFully(bytes)
        bodyDeadline.cancel(false)
        val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
            .decode(ByteBuffer.wrap(bytes)).toString()
        return gson.fromJson(text, JsonObject::class.java)
    }
    private fun frame(type: String, vararg values: Pair<String, Any>) = JsonObject().apply {
        addProperty("type", type)
        values.forEach { (key, value) -> when (value) {
            is Boolean -> addProperty(key, value)
            is Number -> addProperty(key, value)
            else -> addProperty(key, value.toString())
        } }
    }
    private fun b64(data: ByteArray) = Base64.getEncoder().encodeToString(data)
    private fun binary(event: JsonObject, key: String): ByteArray {
        val value = event.get(key); require(value.isJsonPrimitive && value.asJsonPrimitive.isString)
        val text = value.asString
        require(text.length % 4 == 0 && text.matches(Regex("[A-Za-z0-9+/]*={0,2}")))
        return Base64.getDecoder().decode(text)
    }
    private fun write(s: Session, value: JsonObject) {
        val bytes = gson.toJson(value).toByteArray(Charsets.UTF_8)
        require(bytes.size in 1..1_048_576)
        val output = DataOutputStream(s.socket.getOutputStream())
        output.writeInt(bytes.size); output.write(bytes); output.flush()
    }
    private fun enqueue(s: Session, value: JsonObject) {
        try { s.writer.execute {
            try { if (session === s) write(s, value) }
            catch (error: Exception) { callback(s) { fail(s, error) } }
        } } catch (error: Exception) { callback(s) { fail(s, error) } }
    }
    private fun submit(type: String, endpoint: String, key: String, data: ByteArray, completion: (Exception?) -> Unit) {
        val s = session ?: return completion(IllegalStateException("Socket transport is stopped."))
        if (s.pending.size >= 512) return completion(IllegalStateException("Too many relay submissions."))
        val id = UUID.randomUUID().toString()
        val value = frame(type, "id" to id, "endpoint" to endpoint, key to b64(data))
        if (type == "payload") {
            if (endpoint !in s.connected) return completion(IllegalStateException("Peer is disconnected."))
            val link = s.links[endpoint] ?: return completion(IllegalStateException("Peer is disconnected."))
            value.addProperty("link", link)
        }
        s.pending[id] = completion
        s.deadlines[id] = s.timers.schedule({ callback(s) {
            if (s.pending.containsKey(id)) fail(s, TimeoutException("Relay submission timed out."))
        } }, 10, TimeUnit.SECONDS)
        enqueue(s, value)
    }
    override fun requestConnection(endpoint: String, context: ByteArray, completion: (Exception?) -> Unit) =
        submit("request", endpoint, "context", context, completion)
    override fun send(endpoint: String, data: ByteArray, completion: (Exception?) -> Unit) =
        submit("payload", endpoint, "data", data, completion)
    override fun disconnect(endpoint: String) {
        val s = session ?: return
        val link = s.links[endpoint] ?: return
        enqueue(s, frame("disconnect", "endpoint" to endpoint, "link" to link))
    }
    private fun JsonObject.string(key: String, identifier: Boolean = false): String {
        val value = get(key)
        require(value != null && value.isJsonPrimitive && value.asJsonPrimitive.isString)
        return value.asString.also { if (identifier) require(it.isNotEmpty() && it.length <= 256) }
    }
    private fun receive(s: Session, event: JsonObject) {
        val type = event.string("type", true)
        if (type == "ack") {
            val failure = event.get("message")?.let { IllegalStateException(event.string("message")) }
            val id = event.string("id", true)
            s.deadlines.remove(id)?.cancel(false)
            s.pending.remove(id)?.invoke(failure); return
        }
        if (type == "error") throw IllegalStateException(event.string("message"))
        val endpoint = event.string("endpoint", true)
        when (type) {
            "found" -> { s.found.add(endpoint); delegate?.didFind(endpoint, binary(event, "context")) }
            "lost" -> { s.found.remove(endpoint); delegate?.didLose(endpoint) }
            "connecting", "incoming" -> {
                val link = event.string("link", true); s.links[endpoint] = link; s.connected.remove(endpoint)
                if (type == "connecting") delegate?.didChange(endpoint, PeerConnectionState.CONNECTING)
                else delegate?.didRequestConnection(endpoint, binary(event, "context")) { accepted -> callback(s) {
                    if (s.links[endpoint] == link) enqueue(s, frame("accept", "endpoint" to endpoint, "link" to link, "accepted" to accepted))
                } }
            }
            "verify", "connected", "rejected", "disconnected", "payload" -> {
                val link = event.string("link", true)
                if (s.links[endpoint] != link) return
                when (type) {
                    "verify" -> enqueue(s, frame("verify", "endpoint" to endpoint, "link" to link,
                        "accepted" to (delegate?.shouldAcceptVerification(endpoint) == true)))
                    "connected" -> { s.connected.add(endpoint); delegate?.didChange(endpoint, PeerConnectionState.CONNECTED) }
                    "payload" -> { require(endpoint in s.connected); delegate?.didReceive(endpoint, binary(event, "data")) }
                    else -> {
                        s.links.remove(endpoint); s.connected.remove(endpoint)
                        delegate?.didChange(endpoint, if (type == "rejected") PeerConnectionState.REJECTED else PeerConnectionState.DISCONNECTED)
                    }
                }
            }
            else -> error("Unknown relay event.")
        }
    }
    private fun fail(s: Session, error: Exception) {
        val endpoints = s.found.toList(); val links = s.links.keys.toList()
        stop()
        endpoints.forEach { delegate?.didLose(it) }
        links.forEach { delegate?.didChange(it, PeerConnectionState.DISCONNECTED) }
        delegate?.didFail(error)
    }
    override fun stop(): Unit = synchronized(callbackMonitor) {
        val s = session ?: return@synchronized
        session = null
        runCatching { s.socket.close() }
        s.writer.shutdownNow(); s.timers.shutdownNow()
        val pending = s.pending.values.toList(); s.pending.clear()
        pending.forEach { it(IllegalStateException("Socket transport stopped.")) }
    }
}
