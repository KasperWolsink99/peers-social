package nl.kasperwolsink.peers.app

import android.app.Activity
import android.os.Bundle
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
