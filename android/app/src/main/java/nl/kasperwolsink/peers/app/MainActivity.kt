package nl.kasperwolsink.peers.app

import android.app.Activity
import android.os.Bundle
import android.os.Build
import android.Manifest
import android.content.pm.PackageManager
import android.util.Log
import android.view.WindowManager
import android.widget.TextView
import java.util.concurrent.Executors

/** Only a foreground host for this application-layer milestone. */
class MainActivity : Activity() {
    private val startup = Executors.newSingleThreadExecutor()
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val label = TextView(this).apply { text = "Peers"; gravity = android.view.Gravity.CENTER }
        setContentView(label)
        if (!VariantComposition.isTestMode(intent)) {
            val missing = nearbyPermissions().filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
            if (missing.isNotEmpty()) {
                requestPermissions(missing.toTypedArray(), 1)
                return
            }
        }
        startApplication(label)
    }
    private fun nearbyPermissions(): List<String> = when {
        Build.VERSION.SDK_INT >= 33 -> listOf(Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE,
            Manifest.permission.NEARBY_WIFI_DEVICES)
        Build.VERSION.SDK_INT >= 31 -> listOf(Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE,
            Manifest.permission.ACCESS_FINE_LOCATION)
        Build.VERSION.SDK_INT >= 29 -> listOf(Manifest.permission.ACCESS_FINE_LOCATION)
        else -> listOf(Manifest.permission.ACCESS_COARSE_LOCATION)
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 1) {
            val label = TextView(this).apply { gravity = android.view.Gravity.CENTER }
            setContentView(label)
            if (nearbyPermissions().all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }) {
                label.text = "Peers"
                startApplication(label)
            } else {
                label.text = "Nearby permissions are required. Tap to retry."
                label.setOnClickListener { requestPermissions(nearbyPermissions().toTypedArray(), 1) }
            }
        }
    }
    private fun startApplication(label: TextView) {
        startup.execute {
            try { (application as PeersApp).start(intent) }
            catch (error: Exception) {
                Log.e("Peers", "Application startup failed", error)
                runOnUiThread { if (!isDestroyed) label.text = "Peers could not start." }
            }
        }
    }
    override fun onDestroy() { startup.shutdown(); super.onDestroy() }
}
