package com.bulksms.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/**
 * Registers non-exported `BroadcastReceiver` handlers for SMS sent/delivered
 * intents and streams aggregated results to Flutter over [EventChannel].
 */
class SmsBroadcastBridge(
    private val context: Context,
    private val tracker: MultipartSendTracker,
) : EventChannel.StreamHandler {
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var eventSink: EventChannel.EventSink? = null
    private var isRegistered = false

    private val receiver =
        object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent == null) {
                    return
                }
                val action = intent.action ?: return
                val attemptId = intent.getLongExtra(SmsDispatcher.EXTRA_ATTEMPT_ID, -1L)
                val partIndex = intent.getIntExtra(SmsDispatcher.EXTRA_PART_INDEX, -1)
                if (attemptId < 0 || partIndex < 0) {
                    return
                }

                val aggregated =
                    when (action) {
                        SmsDispatcher.ACTION_SMS_SENT ->
                            tracker.recordSentPart(attemptId, partIndex, resultCode)
                        SmsDispatcher.ACTION_SMS_DELIVERED ->
                            tracker.recordDeliveredPart(attemptId, partIndex, resultCode)
                        else -> null
                    } ?: return

                emitEvent(aggregated)
            }
        }

    fun register() {
        if (isRegistered) {
            return
        }
        val filter =
            IntentFilter().apply {
                addAction(SmsDispatcher.ACTION_SMS_SENT)
                addAction(SmsDispatcher.ACTION_SMS_DELIVERED)
            }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(receiver, filter)
        }
        isRegistered = true
    }

    fun unregister() {
        if (!isRegistered) {
            return
        }
        try {
            context.unregisterReceiver(receiver)
        } catch (_: IllegalArgumentException) {
            // Receiver was already unregistered by the system.
        } finally {
            isRegistered = false
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun emitEvent(result: AggregatedSmsResult) {
        val payload = result.toEventMap()
        mainHandler.post {
            eventSink?.success(payload)
        }
    }
}
