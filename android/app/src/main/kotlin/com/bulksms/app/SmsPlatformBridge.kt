package com.bulksms.app

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Registers SMS & ForegroundService platform channels on the application-scoped
 * cached [FlutterEngine] so Activity recreation does not interrupt background work.
 */
class SmsPlatformBridge(
    private val appContext: Context,
) : MethodChannel.MethodCallHandler {
    private companion object {
        const val METHOD_CHANNEL = "com.bulksms.app/sms_methods"
        const val EVENT_CHANNEL = "com.bulksms.app/sms_events"
    }

    private val tracker = MultipartSendTracker()
    private val smsDispatcher = SmsDispatcher(appContext, tracker)
    private val broadcastBridge = SmsBroadcastBridge(appContext, tracker)

    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null

    fun attach(flutterEngine: FlutterEngine) {
        detach()
        broadcastBridge.register()

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        methodChannel =
            MethodChannel(messenger, METHOD_CHANNEL).apply {
                setMethodCallHandler(this@SmsPlatformBridge)
            }
        eventChannel =
            EventChannel(messenger, EVENT_CHANNEL).apply {
                setStreamHandler(broadcastBridge)
            }
    }

    fun detach() {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        broadcastBridge.unregister()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getAvailableSims" -> handleGetAvailableSims(result)
            "sendSms" -> handleSendSms(call, result)
            "startForegroundService" -> handleStartForegroundService(call, result)
            "updateNotification" -> handleUpdateNotification(call, result)
            "stopForegroundService" -> handleStopForegroundService(result)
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

    private fun handleStartForegroundService(call: MethodCall, result: MethodChannel.Result) {
        try {
            SmsForegroundService.start(
                context = appContext,
                title = call.argument<String>("title"),
                text = call.argument<String>("text"),
                progress = call.argument<Number>("progress")?.toInt(),
                max = call.argument<Number>("max")?.toInt(),
            )
            result.success(null)
        } catch (error: Exception) {
            result.error("FOREGROUND_START_FAILED", error.message, null)
        }
    }

    private fun handleUpdateNotification(call: MethodCall, result: MethodChannel.Result) {
        try {
            SmsForegroundService.update(
                context = appContext,
                title = call.argument<String>("title"),
                text = call.argument<String>("text"),
                progress = call.argument<Number>("progress")?.toInt(),
                max = call.argument<Number>("max")?.toInt(),
            )
            result.success(null)
        } catch (error: Exception) {
            result.error("FOREGROUND_UPDATE_FAILED", error.message, null)
        }
    }

    private fun handleStopForegroundService(result: MethodChannel.Result) {
        try {
            SmsForegroundService.stop(appContext)
            result.success(null)
        } catch (error: Exception) {
            result.error("FOREGROUND_STOP_FAILED", error.message, null)
        }
    }
}
