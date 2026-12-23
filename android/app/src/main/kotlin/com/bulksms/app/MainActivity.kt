package com.bulksms.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity(), MethodChannel.MethodCallHandler {
    private companion object {
        const val METHOD_CHANNEL = "com.bulksms.app/sms_methods"
    }

    private lateinit var smsDispatcher: SmsDispatcher
    private var methodChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        smsDispatcher = SmsDispatcher(applicationContext)

        methodChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL).apply {
                setMethodCallHandler(this@MainActivity)
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getAvailableSims" -> handleGetAvailableSims(result)
            else -> result.notImplemented()
        }
    }

    private fun handleGetAvailableSims(result: MethodChannel.Result) {
        try {
            result.success(smsDispatcher.getAvailableSims())
        } catch (error: SecurityException) {
            result.error("PERMISSION_DENIED", error.message, null)
        } catch (error: Exception) {
            result.error("SIM_DISCOVERY_FAILED", error.message, null)
        }
    }
}
