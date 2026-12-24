package nl.kasperwolsink.peers.app

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.enableEdgeToEdge
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.*
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import nl.kasperwolsink.peers.application.api.PeersApplication
import nl.kasperwolsink.peers.app.ui.PeersRoot
import nl.kasperwolsink.peers.app.ui.PeersTheme
import nl.kasperwolsink.peers.app.ui.StatusScreen

class MainActivity : ComponentActivity() {
    private var peers by mutableStateOf<PeersApplication?>(null)
    private var startupError by mutableStateOf<String?>(null)
    private var permissionDenied by mutableStateOf(false)
    private val permissionRequest = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        permissionDenied = nearbyPermissions().any { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (!permissionDenied) startApplication()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val testMode = VariantComposition.isTestMode(intent)
        setContent {
            PeersTheme {
                val active = peers
                when {
                    permissionDenied -> StatusScreen("Nearby permissions are required", "Allow nearby access to discover and share with people around you.", "Try Again", ::requestNearbyPermissions)
                    startupError != null -> StatusScreen("Peers could not start", startupError.orEmpty(), "Try Again", ::startApplication)
                    active != null -> PeersRoot(active, automaticFeedEffects = !testMode)
                    else -> StatusScreen("Finding your peers…")
                }
            }
        }
        if (VariantComposition.isTestMode(intent) || nearbyPermissions().all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }) startApplication()
        else requestNearbyPermissions()
    }

    private fun requestNearbyPermissions() { permissionRequest.launch(nearbyPermissions().toTypedArray()) }
    private fun startApplication() {
        startupError = null
        lifecycleScope.launch {
            try { peers = withContext(Dispatchers.IO) { (application as PeersApp).start(intent) } }
            catch (error: Exception) { startupError = error.message ?: "Please try again." }
        }
    }
    // The pinned Nearby SDK also requires location on Android 13+. Request
    // coarse and fine together so Android 12+ can present its location prompt.
    private fun nearbyPermissions(): List<String> = when {
        Build.VERSION.SDK_INT >= 33 -> listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.NEARBY_WIFI_DEVICES, Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
        Build.VERSION.SDK_INT >= 31 -> listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
        Build.VERSION.SDK_INT >= 29 -> listOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)
        else -> listOf(Manifest.permission.ACCESS_COARSE_LOCATION)
    }
}
