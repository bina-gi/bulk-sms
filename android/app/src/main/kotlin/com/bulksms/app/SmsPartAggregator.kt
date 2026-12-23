package com.bulksms.app

/**
 * Pure Kotlin mapper from Android `SmsManager` / `Activity` result codes to
 * canonical database error codes (`SPEC 3.6`, `DECISIONS.md`).
 */
object SmsErrorMapper {
    const val RESULT_OK = -1
    const val RESULT_ERROR_GENERIC_FAILURE = 1
    const val RESULT_ERROR_RADIO_OFF = 2
    const val RESULT_ERROR_NULL_PDU = 3
    const val RESULT_ERROR_NO_SERVICE = 4

    /**
     * Returns `null` when [resultCode] equals [RESULT_OK], or a canonical
     * error string (`GENERIC_FAILURE` for unknown codes).
     */
    fun mapResultCode(resultCode: Int): String? {
        return when (resultCode) {
            RESULT_OK -> null
            RESULT_ERROR_GENERIC_FAILURE -> "GENERIC_FAILURE"
            RESULT_ERROR_RADIO_OFF -> "RADIO_OFF"
            RESULT_ERROR_NULL_PDU -> "NULL_PDU"
            RESULT_ERROR_NO_SERVICE -> "NO_SERVICE"
            else -> "GENERIC_FAILURE"
        }
    }
}

/**
 * Aggregated result emitted over `EventChannel("com.bulksms.app/sms_events")`.
 */
data class AggregatedSmsResult(
    val logId: Long,
    val attemptId: Long,
    val status: String,
    val errorCode: String? = null,
) {
    fun toEventMap(): Map<String, Any?> = mapOf(
        "logId" to logId,
        "attemptId" to attemptId,
        "status" to status,
        "errorCode" to errorCode,
    )
}

/**
 * Aggregates per-part `sent` and `delivered` broadcast callbacks for multipart SMS.
 *
 * An attempt is reported as `sent` (or `delivered`) only once every part has
 * completed with [SmsErrorMapper.RESULT_OK]. Any failed part fails the attempt.
 */
class MultipartSendTracker {
    private data class PartBuffer(
        val logId: Long,
        val totalParts: Int,
        val receivedIndices: MutableSet<Int> = mutableSetOf(),
        var firstErrorCode: String? = null,
    )

    private val pendingSent = mutableMapOf<Long, PartBuffer>()
    private val pendingDelivery = mutableMapOf<Long, PartBuffer>()

    @Synchronized
    fun registerAttempt(logId: Long, attemptId: Long, totalParts: Int) {
        require(totalParts >= 1) { "totalParts must be >= 1" }
        pendingSent[attemptId] = PartBuffer(logId = logId, totalParts = totalParts)
        pendingDelivery[attemptId] = PartBuffer(logId = logId, totalParts = totalParts)
    }

    @Synchronized
    fun cancelAttempt(attemptId: Long) {
        pendingSent.remove(attemptId)
        pendingDelivery.remove(attemptId)
    }

    @Synchronized
    fun recordSentPart(
        attemptId: Long,
        partIndex: Int,
        resultCode: Int,
    ): AggregatedSmsResult? {
        val buffer = pendingSent[attemptId] ?: return null
        if (partIndex < 0 || partIndex >= buffer.totalParts) {
            return null
        }
        if (!buffer.receivedIndices.add(partIndex)) {
            return null
        }

        val mappedError = SmsErrorMapper.mapResultCode(resultCode)
        if (mappedError != null && buffer.firstErrorCode == null) {
            buffer.firstErrorCode = mappedError
        }

        if (buffer.receivedIndices.size < buffer.totalParts) {
            return null
        }

        pendingSent.remove(attemptId)
        val error = buffer.firstErrorCode
        if (error != null) {
            // Failed dispatches will not receive carrier delivery reports.
            pendingDelivery.remove(attemptId)
            return AggregatedSmsResult(
                logId = buffer.logId,
                attemptId = attemptId,
                status = "failed",
                errorCode = error,
            )
        }

        return AggregatedSmsResult(
            logId = buffer.logId,
            attemptId = attemptId,
            status = "sent",
        )
    }

    @Synchronized
    fun recordDeliveredPart(
        attemptId: Long,
        partIndex: Int,
        resultCode: Int,
    ): AggregatedSmsResult? {
        val buffer = pendingDelivery[attemptId] ?: return null
        if (partIndex < 0 || partIndex >= buffer.totalParts) {
            return null
        }
        if (!buffer.receivedIndices.add(partIndex)) {
            return null
        }

        val mappedError = SmsErrorMapper.mapResultCode(resultCode)
        if (mappedError != null && buffer.firstErrorCode == null) {
            buffer.firstErrorCode = mappedError
        }

        if (buffer.receivedIndices.size < buffer.totalParts) {
            return null
        }

        pendingDelivery.remove(attemptId)
        val error = buffer.firstErrorCode
        return if (error == null) {
            AggregatedSmsResult(
                logId = buffer.logId,
                attemptId = attemptId,
                status = "delivered",
            )
        } else {
            AggregatedSmsResult(
                logId = buffer.logId,
                attemptId = attemptId,
                status = "failed",
                errorCode = error,
            )
        }
    }
}
