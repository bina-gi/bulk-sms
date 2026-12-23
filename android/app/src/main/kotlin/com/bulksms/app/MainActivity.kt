package com.bulksms.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity(), MethodChannel.MethodCallHandler {
    private companion object {
        const val METHOD_CHANNEL = "com.bulksms.app/sms_methods"
        const val EVENT_CHANNEL = "com.bulksms.app/sms_events"
    }

    private val tracker = MultipartSendTracker()
    private lateinit var smsDispatcher: SmsDispatcher
    private lateinit var broadcastBridge: SmsBroadcastBridge
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        smsDispatcher = SmsDispatcher(applicationContext, tracker)
        broadcastBridge = SmsBroadcastBridge(applicationContext, tracker)
        broadcastBridge.register()

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        methodChannel =
            MethodChannel(messenger, METHOD_CHANNEL).apply {
                setMethodCallHandler(this@MainActivity)
            }
        eventChannel =
            EventChannel(messenger, EVENT_CHANNEL).apply {
                setStreamHandler(broadcastBridge)
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        if (::broadcastBridge.isInitialized) {
            broadcastBridge.unregister()
        }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getAvailableSims" -> handleGetAvailableSims(result)
            "sendSms" -> handleSendSms(call, result)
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

    private fun handleSendSms(call: MethodCall, result: MethodChannel.Result) {
        val logId = call.argument<Number>("logId")?.toLong()
        val attemptId = call.argument<Number>("attemptId")?.toLong()
        val phoneNumber = call.argument<String>("phoneNumber")
        val message = call.argument<String>("message")
        val subscriptionId = call.argument<Number>("subscriptionId")?.toInt()

        if (logId == null ||
            attemptId == null ||
            phoneNumber == null ||
            message == null ||
            subscriptionId == null
        ) {
            result.error(
                "INVALID_ARGS",
                "logId, attemptId, phoneNumber, message, and subscriptionId are required.",
                null,
            )
            return
        }

        try {
            smsDispatcher.sendSms(
                logId = logId,
                attemptId = attemptId,
                phoneNumber = phoneNumber,
                message = message,
                subscriptionId = subscriptionId,
            )
            result.success(null)
        } catch (error: SecurityException) {
            result.error("PERMISSION_DENIED", error.message, null)
        } catch (error: IllegalArgumentException) {
            result.error("INVALID_ARGS", error.message, null)
        } catch (error: Exception) {
            result.error("SEND_FAILED", error.message, null)
        }
    }
}
