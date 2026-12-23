package com.bulksms.app

import android.app.Application
import android.content.Context
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * Caches a single application-wide [FlutterEngine] so configuration changes and
 * Activity recreation do not interrupt background SMS dispatch, while allowing
 * [SmsForegroundService.onTaskRemoved] to destroy it permanently on swipe-away.
 */
class BulkSmsApplication : Application() {
    companion object {
        const val CACHED_ENGINE_ID = "bulk_sms_cached_engine"

        fun from(context: Context): BulkSmsApplication {
            return context.applicationContext as BulkSmsApplication
        }

        fun destroyCachedEngine(context: Context) {
            (context.applicationContext as? BulkSmsApplication)?.destroyCachedEngine()
        }
    }

    private var cachedEngine: FlutterEngine? = null
    private var platformBridge: SmsPlatformBridge? = null

    @Synchronized
    fun getOrCreateCachedEngine(): FlutterEngine {
        cachedEngine?.let { return it }

        val loader = FlutterInjector.instance().flutterLoader()
        if (!loader.initialized()) {
            loader.startInitialization(this)
            loader.ensureInitializationComplete(this, null)
        }

        val engine = FlutterEngine(this)
        val bridge = SmsPlatformBridge(this).also { it.attach(engine) }
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint.createDefault(),
        )

        FlutterEngineCache.getInstance().put(CACHED_ENGINE_ID, engine)
        cachedEngine = engine
        platformBridge = bridge
        return engine
    }

    @Synchronized
    fun destroyCachedEngine() {
        platformBridge?.detach()
        platformBridge = null

        FlutterEngineCache.getInstance().remove(CACHED_ENGINE_ID)
        cachedEngine?.destroy()
        cachedEngine = null
    }
}
