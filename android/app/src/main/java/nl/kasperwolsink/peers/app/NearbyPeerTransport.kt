package nl.kasperwolsink.peers.app

import android.content.Context
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.bluetooth.BluetoothAdapter
import android.net.wifi.WifiManager
import androidx.core.content.ContextCompat
import com.google.android.gms.nearby.Nearby
import com.google.android.gms.nearby.connection.*
import nl.kasperwolsink.peers.application.sync.*

/** Cluster transport shared with iOS. All callbacks enter the application monitor.
 * One in-flight payload per link preserves production packet order. Epoch/link tokens
 * prevent stopped SDK tasks and replaced links from mutating a new session.
 */
class NearbyPeerTransport(context: Context) : RefreshableTransport {
    private val app = context.applicationContext
    private var announcement = byteArrayOf()
    private var receiver: BroadcastReceiver? = null
    private val operations = mutableMapOf<RadioService, Any>()
    private val client = Nearby.getConnectionsClient(context.applicationContext)
    private var monitor: Any = this
    override fun bindCallbackMonitor(monitor: Any) { this.monitor = monitor }
    override var delegate: PeerTransportDelegate? = null
    private var epoch = 0L
    private var running = false
    private val links = mutableMapOf<String, Link>()
    private class Submission(val payload: Payload, val completion: (Exception?) -> Unit)
    private class Link(val outgoing: Boolean) {
        val queue = ArrayDeque<Submission>()
        var connected = false
    }
    private fun callback(token: Long, action: () -> Unit) = synchronized(monitor) {
        if (running && epoch == token) action()
    }
    override fun start(context: ByteArray): Unit = synchronized(monitor) {
        stop()
        running = true
        val token = epoch
        announcement = context.copyOf()
        val changes = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) = callback(token) {
                if (isInitialStickyBroadcast) return@callback
                when (intent.action) {
                    BluetoothAdapter.ACTION_STATE_CHANGED ->
                        if (intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1) == BluetoothAdapter.STATE_ON)
                            delegate?.radioChanged("Bluetooth restored")
                    WifiManager.WIFI_STATE_CHANGED_ACTION ->
                        if (intent.getIntExtra(WifiManager.EXTRA_WIFI_STATE, -1) == WifiManager.WIFI_STATE_ENABLED)
                            delegate?.radioChanged("Wi-Fi restored")
                }
            }
        }
        ContextCompat.registerReceiver(app, changes, IntentFilter().apply {
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
            addAction(WifiManager.WIFI_STATE_CHANGED_ACTION)
        }, ContextCompat.RECEIVER_EXPORTED)
        receiver = changes
        RadioService.entries.forEach { runService(it, false) }
    }
    override fun restart(service: RadioService) = synchronized(monitor) {
        if (running) runService(service, true)
    }
    private fun runService(service: RadioService, restart: Boolean) {
        val token = epoch
        val operation = Any()
        operations[service] = operation
        fun current(action: () -> Unit) = callback(token) {
            if (operations[service] === operation) action()
        }
        val discovery = object : EndpointDiscoveryCallback() {
            override fun onEndpointFound(endpoint: String, info: DiscoveredEndpointInfo) = current {
                delegate?.didFind(endpoint, info.endpointInfo)
            }
            override fun onEndpointLost(endpoint: String) = current { delegate?.didLose(endpoint) }
        }
        try {
            val task = when (service) {
                RadioService.ADVERTISING -> {
                    if (restart) client.stopAdvertising()
                    client.startAdvertising(announcement, "com.example.peers", lifecycle(token),
                        AdvertisingOptions.Builder().setStrategy(Strategy.P2P_CLUSTER).build())
                }
                RadioService.DISCOVERY -> {
                    if (restart) client.stopDiscovery()
                    client.startDiscovery("com.example.peers", discovery,
                        DiscoveryOptions.Builder().setStrategy(Strategy.P2P_CLUSTER).build())
                }
            }
            task.addOnSuccessListener { current { delegate?.radioResult(service, null) } }
                .addOnFailureListener { error -> current { delegate?.radioResult(service, error.message ?: "Start failed") } }
        } catch (error: Exception) { delegate?.radioResult(service, error.message ?: "Start failed") }
    }
    override fun stop() = synchronized(monitor) {
        running = false
        epoch++
        receiver?.let { app.unregisterReceiver(it) }
        receiver = null
        operations.clear()
        links.clear()
        client.stopAdvertising()
        client.stopDiscovery()
        client.stopAllEndpoints()
    }
    private fun lifecycle(token: Long, requestedEndpoint: String? = null, requestedLink: Link? = null) =
        object : ConnectionLifecycleCallback() {
            private val acceptedLinks = mutableMapOf<String, Link>()
            override fun onConnectionInitiated(endpoint: String, info: ConnectionInfo) = callback(token) {
                if (requestedEndpoint != null && (endpoint != requestedEndpoint || links[endpoint] !== requestedLink)) return@callback
                val previous = links[endpoint]
                val link = if (info.isIncomingConnection) Link(false).also { links[endpoint] = it }
                    else links[endpoint] ?: return@callback
                acceptedLinks[endpoint] = link
                if (previous == null || link.outgoing) delegate?.didChange(endpoint, PeerConnectionState.CONNECTING)
                fun respond(accepted: Boolean) = callback(token) {
                    if (links[endpoint] !== link) return@callback
                    if (accepted && delegate?.shouldAcceptVerification(endpoint) == true) {
                        client.acceptConnection(endpoint, payloads(token, endpoint, link))
                            .addOnFailureListener { error -> callback(token) {
                                if (links[endpoint] === link) delegate?.didFail(error)
                            } }
                    } else {
                        if (previous != null && previous !== link) {
                            links[endpoint] = previous
                            if (previous.outgoing) acceptedLinks.remove(endpoint)
                            else acceptedLinks[endpoint] = previous
                        }
                        client.rejectConnection(endpoint)
                    }
                }
                if (link.outgoing) respond(true)
                else delegate?.didRequestConnection(endpoint, info.endpointInfo, ::respond) ?: respond(false)
            }
            override fun onConnectionResult(endpoint: String, resolution: ConnectionResolution) = callback(token) {
                val link = acceptedLinks[endpoint] ?: return@callback
                if (links[endpoint] !== link) return@callback
                if (resolution.status.isSuccess) {
                    link.connected = true
                    delegate?.didChange(endpoint, PeerConnectionState.CONNECTED)
                } else {
                    links.remove(endpoint)
                    delegate?.didChange(endpoint, if (resolution.status.statusCode == ConnectionsStatusCodes.STATUS_CONNECTION_REJECTED)
                        PeerConnectionState.REJECTED else PeerConnectionState.DISCONNECTED)
                }
            }
            override fun onDisconnected(endpoint: String) = callback(token) {
                val link = acceptedLinks.remove(endpoint) ?: return@callback
                if (links[endpoint] === link) {
                    links.remove(endpoint)
                    delegate?.didChange(endpoint, PeerConnectionState.DISCONNECTED)
                }
            }
        }
    private fun payloads(token: Long, endpoint: String, link: Link) = object : PayloadCallback() {
        override fun onPayloadReceived(source: String, payload: Payload) = callback(token) {
            if (source == endpoint && links[endpoint] === link && link.connected) {
                payload.asBytes()?.let { delegate?.didReceive(endpoint, it) }
                    ?: delegate?.didFail(IllegalArgumentException("Unexpected Nearby payload type."))
            }
        }
        override fun onPayloadTransferUpdate(source: String, update: PayloadTransferUpdate) = callback(token) {
            if (source != endpoint || links[endpoint] !== link) return@callback
            val pending = link.queue.firstOrNull() ?: return@callback
            if (pending.payload.id != update.payloadId) return@callback
            when (update.status) {
                PayloadTransferUpdate.Status.SUCCESS -> {
                    link.queue.removeFirst()
                    pending.completion(null)
                    if (links[endpoint] === link) submit(token, endpoint, link)
                }
                PayloadTransferUpdate.Status.FAILURE, PayloadTransferUpdate.Status.CANCELED -> {
                    link.queue.removeFirst()
                    pending.completion(IllegalStateException("Nearby payload transfer failed."))
                    if (links[endpoint] === link) disconnect(endpoint)
                }
            }
        }
    }
    override fun requestConnection(endpoint: String, context: ByteArray, completion: (Exception?) -> Unit): Unit = synchronized(monitor) {
        if (!running) { completion(IllegalStateException("Nearby transport is stopped.")); return@synchronized }
        val token = epoch
        val link = Link(true).also { links[endpoint] = it }
        try {
            client.requestConnection(context.copyOf(), endpoint, lifecycle(token, endpoint, link))
                .addOnSuccessListener { callback(token) { if (links[endpoint] === link) completion(null) } }
                .addOnFailureListener { error -> callback(token) { if (links[endpoint] === link) completion(error) } }
        } catch (error: Exception) { completion(error) }
    }
    override fun send(endpoint: String, data: ByteArray, completion: (Exception?) -> Unit) = synchronized(monitor) {
        val link = links[endpoint]
        if (!running || link?.connected != true) {
            completion(IllegalStateException("Nearby endpoint is disconnected.")); return@synchronized
        }
        link.queue.addLast(Submission(Payload.fromBytes(data.copyOf()), completion))
        if (link.queue.size == 1) submit(epoch, endpoint, link)
    }
    private fun submit(token: Long, endpoint: String, link: Link) {
        val pending = link.queue.firstOrNull() ?: return
        try {
            client.sendPayload(endpoint, pending.payload).addOnFailureListener { error -> callback(token) {
                if (links[endpoint] === link && link.queue.firstOrNull() === pending) {
                    link.queue.removeFirst()
                    pending.completion(error)
                    if (links[endpoint] === link) disconnect(endpoint)
                }
            } }
        } catch (error: Exception) {
            pending.completion(error)
            if (links[endpoint] === link) disconnect(endpoint)
        }
    }
    override fun disconnect(endpoint: String) = synchronized(monitor) {
        val removed = links.remove(endpoint)
        client.disconnectFromEndpoint(endpoint)
        if (removed != null && running) delegate?.didChange(endpoint, PeerConnectionState.DISCONNECTED)
    }
}
