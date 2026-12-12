package nl.kasperwolsink.peers.app.development

import android.util.Log
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.Locale
import java.util.concurrent.Executors

/** Loopback only, one request per connection, bounded framing and serialized application access. */
internal class TestHTTPServer(port: Int, private val router: TestHTTPRouter) : AutoCloseable {
    private val listener = ServerSocket(port, 16, InetAddress.getByName("127.0.0.1"))
    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var active: Socket? = null

    fun start() {
        worker.execute {
            while (!listener.isClosed) {
                try {
                    listener.accept().use { socket ->
                        active = socket
                        socket.soTimeout = 5000
                        val started = System.nanoTime()
                        var operation = "request framing"
                        val response = try {
                            val request = readRequest(socket)
                            operation = "${request.method} ${request.path}"
                            Log.d("Peers", "Test HTTP started: $operation")
                            router.handle(request)
                        }
                        catch (error: HTTPFailure) { router.failure(error) }
                        catch (error: SocketTimeoutException) {
                            router.failure(HTTPFailure(408, "request_timeout", "The request timed out."))
                        }
                        val elapsedMs = (System.nanoTime() - started) / 1_000_000
                        Log.d("Peers", "Test HTTP handled: $operation -> ${response.status} in ${elapsedMs}ms")
                        writeResponse(socket, response)
                    }
                } catch (error: Exception) {
                    if (!listener.isClosed) Log.e("Peers", "Test HTTP connection failed", error)
                } finally { active = null }
            }
        }
    }

    private fun readRequest(socket: Socket): HTTPRequest {
        val input = BufferedInputStream(socket.getInputStream())
        val head = ByteArrayOutputStream()
        var tail = 0
        while (true) {
            val byte = input.read()
            if (byte < 0) malformed()
            head.write(byte)
            tail = (tail shl 8) or byte
            if (head.size() > 16 * 1024) throw HTTPFailure(431, "headers_too_large", "Headers exceed 16 KiB.")
            if (tail == 0x0d0a0d0a) break
        }
        val lines = head.toString("ISO-8859-1").removeSuffix("\r\n\r\n").split("\r\n")
        val first = lines.first().split(' ')
        if (first.size != 3 || first[2] !in listOf("HTTP/1.0", "HTTP/1.1") ||
            !first[0].matches(TOKEN) || !first[1].startsWith('/') || first[1].any { it.code <= 32 }) malformed()
        val headers = mutableMapOf<String, String>()
        for (line in lines.drop(1)) {
            val split = line.indexOf(':')
            if (split < 1) malformed()
            val key = line.substring(0, split).lowercase(Locale.ROOT)
            val value = line.substring(split + 1).trim(' ', '\t')
            if (!key.matches(TOKEN) || key in headers || value.any { it.code < 32 && it != '\t' }) malformed()
            headers[key] = value
        }
        if (first[2] == "HTTP/1.1" && headers["host"].isNullOrEmpty()) malformed()
        if ("transfer-encoding" in headers) throw HTTPFailure(400, "unsupported_transfer_encoding", "Use Content-Length; chunked requests are not supported.")
        if ("expect" in headers) throw HTTPFailure(417, "unsupported_expectation", "Send the body without an Expect header.")
        if (first[0] == "POST" && "content-length" !in headers) throw HTTPFailure(411, "length_required", "POST requests require Content-Length.")
        val rawLength = headers["content-length"] ?: "0"
        if (!rawLength.matches(Regex("[0-9]+"))) malformed()
        val length = rawLength.toLongOrNull() ?: malformed()
        if (length > 24 * 1024 * 1024) throw HTTPFailure(413, "body_too_large", "The JSON body exceeds 24 MiB.")
        val body = ByteArray(length.toInt())
        var offset = 0
        while (offset < body.size) {
            val count = input.read(body, offset, body.size - offset)
            if (count < 0) malformed()
            offset += count
        }
        return HTTPRequest(first[0], first[1], headers, body)
    }

    private fun writeResponse(socket: Socket, response: HTTPResponse) {
        val body = router.encode(response)
        val reason = when (response.status) {
            200 -> "OK"; 201 -> "Created"; 400 -> "Bad Request"; 404 -> "Not Found"
            405 -> "Method Not Allowed"; 408 -> "Request Timeout"; 409 -> "Conflict"
            411 -> "Length Required"; 413 -> "Content Too Large"; 415 -> "Unsupported Media Type"
            417 -> "Expectation Failed"; 431 -> "Request Header Fields Too Large"
            503 -> "Service Unavailable"; else -> "Internal Server Error"
        }
        val head = buildString {
            append("HTTP/1.1 ${response.status} $reason\r\n")
            append("Content-Type: application/json; charset=utf-8\r\nContent-Length: ${body.size}\r\n")
            append("Connection: close\r\nCache-Control: no-store\r\n")
            response.headers.forEach { (key, value) -> append("$key: $value\r\n") }
            append("\r\n")
        }
        socket.getOutputStream().apply { write(head.toByteArray(Charsets.US_ASCII)); write(body); flush() }
    }

    override fun close() { listener.close(); active?.close(); worker.shutdownNow() }
    private fun malformed(): Nothing = throw HTTPFailure(400, "malformed_http", "Malformed HTTP request.")
    companion object { private val TOKEN = Regex("[!#$%&'*+.^_`|~0-9A-Za-z-]+") }
}
