package nl.kasperwolsink.peers.app

import android.content.Context
import android.content.Intent

internal object VariantComposition {
    fun create(context: Context, intent: Intent): AppRuntime = AppRuntime(AppComposition.production(context))
}
