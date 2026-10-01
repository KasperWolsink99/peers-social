package nl.kasperwolsink.peers.app.development

import com.google.gson.JsonObject
import com.google.gson.JsonParser
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import nl.kasperwolsink.peers.application.sync.*
import org.junit.Assert.*
import org.junit.Test

class SocketTestTransportTest {
    private class Harness : AutoCloseable, PeerTransportDelegate {
        private val server = ServerSocket(0, 1, java.net.InetAddress.getByName("127.0.0.1"))
        val transport = SocketTestTransport("127.0.0.1", server.localPort, "secret", "alice")
        val callbacks = LinkedBlockingQueue<String>()
        val approvals = LinkedBlockingQueue<(Boolean) -> Unit>()
        private val peer: Socket
        private val input: DataInputStream
        private val output: DataOutputStream
        init {
            transport.delegate = this
            transport.start(byteArrayOf(0, 1))
            server.soTimeout = 3000
            peer = server.accept().apply { soTimeout = 3000 }
            input = DataInputStream(peer.getInputStream())
            output = DataOutputStream(peer.getOutputStream())
            val registration = command()
            assertEquals("register", registration.get("type").asString)
            assertEquals("AAE=", registration.get("context").asString)
            assertEquals("secret", registration.get("token").asString)
            event("""{"type":"registered","version":1}""", fragmented = true)
        }
        fun peerEndOfStream(): Int = input.read()
        fun invalidFrameLength(size: Int) { output.writeInt(size); output.flush() }
        fun command(): JsonObject {
            val size = input.readInt()
            val bytes = ByteArray(size); input.readFully(bytes)
            return JsonParser.parseString(bytes.toString(Charsets.UTF_8)).asJsonObject
        }
        fun event(json: String, fragmented: Boolean = false) {
            val bytes = json.toByteArray()
            if (fragmented) {
                val header = java.nio.ByteBuffer.allocate(4).putInt(bytes.size).array()
                (header + bytes).forEach { output.writeByte(it.toInt()); output.flush() }
            } else { output.writeInt(bytes.size); output.write(bytes); output.flush() }
        }
        fun callback(expected: String) { assertEquals(expected, callbacks.poll(3, TimeUnit.SECONDS)) }
        fun connect() {
            event("""{"type":"connecting","endpoint":"bob","link":"one"}""")
            callback("CONNECTING")
            event("""{"type":"verify","endpoint":"bob","link":"one"}""")
            assertTrue(command().get("accepted").asBoolean)
            event("""{"type":"connected","endpoint":"bob","link":"one"}""")
            callback("CONNECTED")
        }
        override fun didFind(endpoint: String, context: ByteArray) {
            callbacks.add("found:$endpoint:${context.joinToString()}")
        }
        override fun didLose(endpoint: String) { callbacks.add("lost:$endpoint") }
        override fun didFail(error: Exception) { callbacks.add("failed") }
        override fun didRequestConnection(endpoint: String, context: ByteArray, respond: (Boolean) -> Unit) {
            approvals.add(respond)
        }
        override fun shouldAcceptVerification(endpoint: String) = true
        override fun didReceive(endpoint: String, data: ByteArray) { callbacks.add("payload:${data.joinToString()}") }
        override fun didChange(endpoint: String, state: PeerConnectionState) { callbacks.add(state.name) }
        override fun close() { transport.stop(); peer.close(); server.close() }
    }

    @Test fun fragmentedFramesAndOrderedOpaquePayloadsUseRelayAcknowledgements() {
        Harness().use { h ->
            h.event("""{"type":"found","endpoint":"bob","context":"AAH/"}""", fragmented = true)
            h.callback("found:bob:0, 1, -1")
            h.connect()
            val completed = LinkedBlockingQueue<Boolean>()
            h.transport.send("bob", byteArrayOf(1, 2)) { completed.add(it == null) }
            h.transport.send("bob", byteArrayOf(3, 4)) { completed.add(it == null) }
            val first = h.command(); val second = h.command()
            assertEquals("AQI=", first.get("data").asString)
            assertEquals("AwQ=", second.get("data").asString)
            assertEquals("one", first.get("link").asString)
            assertTrue(completed.isEmpty())
            for (command in listOf(first, second)) h.event("""{"type":"ack","id":"${command.get("id").asString}"}""")
            assertEquals(true, completed.poll(3, TimeUnit.SECONDS))
            assertEquals(true, completed.poll(3, TimeUnit.SECONDS))
            h.event("""{"type":"payload","endpoint":"bob","link":"one","data":"AAH/"}""")
            h.callback("payload:0, 1, -1")
        }
    }

    @Test fun oldApprovalAndPayloadCannotAffectReplacementLink() {
        Harness().use { h ->
            h.event("""{"type":"incoming","endpoint":"bob","link":"old","context":"AAE="}""")
            val oldApproval = requireNotNull(h.approvals.poll(3, TimeUnit.SECONDS))
            h.event("""{"type":"disconnected","endpoint":"bob","link":"old"}""")
            h.callback("DISCONNECTED")
            h.event("""{"type":"incoming","endpoint":"bob","link":"new","context":"AAE="}""")
            val newApproval = requireNotNull(h.approvals.poll(3, TimeUnit.SECONDS))
            oldApproval(true)
            newApproval(false)
            val decision = h.command()
            assertEquals("new", decision.get("link").asString)
            assertFalse(decision.get("accepted").asBoolean)
            h.event("""{"type":"payload","endpoint":"bob","link":"old","data":"AAE="}""")
            h.event("""{"type":"rejected","endpoint":"bob","link":"new"}""")
            h.callback("REJECTED") // The ordered stale payload produced no callback.
            assertTrue(h.callbacks.isEmpty())
        }
    }

    @Test fun stopFailsPendingSubmissionsAndInvalidatesApprovalCallbacks() {
        Harness().use { h ->
            h.event("""{"type":"incoming","endpoint":"bob","link":"one","context":"AAE="}""")
            val approval = requireNotNull(h.approvals.poll(3, TimeUnit.SECONDS))
            val completed = LinkedBlockingQueue<Boolean>()
            h.transport.requestConnection("carol", byteArrayOf(1)) { completed.add(it != null) }
            assertEquals("request", h.command().get("type").asString)
            h.transport.stop()
            assertEquals(true, completed.poll(3, TimeUnit.SECONDS))
            approval(true)
            assertEquals(-1, h.peerEndOfStream())
            assertTrue(h.callbacks.isEmpty())
        }
    }

    @Test fun fatalRelayErrorLosesPeersDisconnectsLinksAndFailsPendingSubmission() {
        Harness().use { h ->
            h.event("""{"type":"found","endpoint":"bob","context":"AAE="}""")
            h.callback("found:bob:0, 1")
            h.connect()
            val completed = LinkedBlockingQueue<Boolean>()
            h.transport.send("bob", byteArrayOf(1)) { completed.add(it != null) }
            h.command()
            h.event("""{"type":"error","message":"relay failed"}""")
            assertEquals(true, completed.poll(3, TimeUnit.SECONDS))
            h.callback("lost:bob")
            h.callback("DISCONNECTED")
            h.callback("failed")
            assertEquals(-1, h.peerEndOfStream())
        }
    }

    @Test fun invalidFrameLengthsCloseTheSession() {
        for (size in listOf(0, 1_048_577, -1)) Harness().use { h ->
            h.invalidFrameLength(size)
            h.callback("failed")
            assertEquals(-1, h.peerEndOfStream())
        }
    }

}
