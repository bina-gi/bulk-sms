package com.bulksms.app

import android.Manifest
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.telephony.SmsManager
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import java.util.concurrent.atomic.AtomicInteger

/**
 * Handles SIM discovery and API-level-aware multipart SMS dispatch across
 * Android 6.0 (API 23) through Android 15 (API 35+).
 */
class SmsDispatcher(
    private val context: Context,
    private val tracker: MultipartSendTracker = MultipartSendTracker(),
) {
    companion object {
        const val ACTION_SMS_SENT = "com.bulksms.app.SMS_SENT"
        const val ACTION_SMS_DELIVERED = "com.bulksms.app.SMS_DELIVERED"
        const val EXTRA_LOG_ID = "extra_log_id"
        const val EXTRA_ATTEMPT_ID = "extra_attempt_id"
        const val EXTRA_PART_INDEX = "extra_part_index"
    }

    private val requestCodeSequence = AtomicInteger(1)

    /**
     * Returns active SIM subscriptions sorted by `slotIndex`, or throws
     * [SecurityException] if `READ_PHONE_STATE` is not granted.
     */
    fun getAvailableSims(): List<Map<String, Any>> {
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            throw SecurityException("READ_PHONE_STATE permission is required to read SIM cards.")
        }

        val subscriptionManager = getSubscriptionManager() ?: return emptyList()
        val subscriptions: List<SubscriptionInfo> =
            subscriptionManager.activeSubscriptionInfoList ?: return emptyList()

        return subscriptions
            .sortedBy { it.simSlotIndex }
            .map { info ->
                val carrier = info.carrierName?.toString()?.trim().orEmpty()
                val display = info.displayName?.toString()?.trim().orEmpty()
                mapOf(
                    "subscriptionId" to info.subscriptionId,
                    "slotIndex" to info.simSlotIndex,
                    "carrierName" to carrier,
                    "displayName" to display.ifEmpty { carrier },
                )
            }
    }

    /**
     * Divides [message] and dispatches via `sendMultipartTextMessage` on the
     * selected [subscriptionId]. Never logs numbers or message content.
     */
    fun sendSms(
        logId: Long,
        attemptId: Long,
        phoneNumber: String,
        message: String,
        subscriptionId: Int,
    ) {
        if (context.checkSelfPermission(Manifest.permission.SEND_SMS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            throw SecurityException("SEND_SMS permission is required to send SMS.")
        }
        require(phoneNumber.isNotBlank()) { "phoneNumber must not be blank." }
        require(message.isNotEmpty()) { "message must not be empty." }

        val smsManager = getSmsManagerForSubscription(subscriptionId)
        val parts = smsManager.divideMessage(message).let { divided ->
            if (divided.isEmpty()) arrayListOf(message) else divided
        }

        val partCount = parts.size
        tracker.registerAttempt(logId = logId, attemptId = attemptId, totalParts = partCount)

        val sentIntents = ArrayList<PendingIntent>(partCount)
        val deliveryIntents = ArrayList<PendingIntent>(partCount)

        for (partIndex in 0 until partCount) {
            sentIntents.add(
                createBroadcastPendingIntent(
                    action = ACTION_SMS_SENT,
                    logId = logId,
                    attemptId = attemptId,
                    partIndex = partIndex,
                ),
            )
            deliveryIntents.add(
                createBroadcastPendingIntent(
                    action = ACTION_SMS_DELIVERED,
                    logId = logId,
                    attemptId = attemptId,
                    partIndex = partIndex,
                ),
            )
        }

        try {
            smsManager.sendMultipartTextMessage(
                phoneNumber,
                null,
                parts,
                sentIntents,
                deliveryIntents,
            )
        } catch (error: Exception) {
            tracker.cancelAttempt(attemptId)
            throw error
        }
    }

    private fun createBroadcastPendingIntent(
        action: String,
        logId: Long,
        attemptId: Long,
        partIndex: Int,
    ): PendingIntent {
        val intent =
            Intent(action).apply {
                setPackage(context.packageName)
                putExtra(EXTRA_LOG_ID, logId)
                putExtra(EXTRA_ATTEMPT_ID, attemptId)
                putExtra(EXTRA_PART_INDEX, partIndex)
            }
        val flags =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
        val requestCode = requestCodeSequence.getAndIncrement()
        return PendingIntent.getBroadcast(context, requestCode, intent, flags)
    }

    @Suppress("DEPRECATION")
    private fun getSubscriptionManager(): SubscriptionManager? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(SubscriptionManager::class.java)
        } else {
            SubscriptionManager.from(context)
        }
    }

    @Suppress("DEPRECATION")
    private fun getSmsManagerForSubscription(subscriptionId: Int): SmsManager {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val manager =
                context.getSystemService(SmsManager::class.java)
                    ?: throw IllegalStateException("SmsManager system service is unavailable.")
            manager.createForSubscriptionId(subscriptionId)
        } else {
            SmsManager.getSmsManagerForSubscriptionId(subscriptionId)
        }
    }
}
