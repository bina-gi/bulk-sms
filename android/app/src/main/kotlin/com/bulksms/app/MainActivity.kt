package com.bulksms.app

import android.content.Context
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine {
        return BulkSmsApplication.from(context).getOrCreateCachedEngine()
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false
}
