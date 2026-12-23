package com.bulksms.app

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager

/**
 * Handles active SIM discovery across Android 6.0 (API 23) through Android 15 (API 35+).
 */
class SmsDispatcher(private val context: Context) {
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

    @Suppress("DEPRECATION")
    private fun getSubscriptionManager(): SubscriptionManager? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(SubscriptionManager::class.java)
        } else {
            SubscriptionManager.from(context)
        }
    }
}
