package com.bulksms.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SmsPartAggregatorTest {
    @Test
    fun errorMapperMapsKnownAndUnknownCodes() {
        assertNull(SmsErrorMapper.mapResultCode(SmsErrorMapper.RESULT_OK))
        assertEquals(
            "GENERIC_FAILURE",
            SmsErrorMapper.mapResultCode(SmsErrorMapper.RESULT_ERROR_GENERIC_FAILURE),
        )
        assertEquals(
            "RADIO_OFF",
            SmsErrorMapper.mapResultCode(SmsErrorMapper.RESULT_ERROR_RADIO_OFF),
        )
        assertEquals(
            "NULL_PDU",
            SmsErrorMapper.mapResultCode(SmsErrorMapper.RESULT_ERROR_NULL_PDU),
        )
        assertEquals(
            "NO_SERVICE",
            SmsErrorMapper.mapResultCode(SmsErrorMapper.RESULT_ERROR_NO_SERVICE),
        )
        assertEquals("GENERIC_FAILURE", SmsErrorMapper.mapResultCode(99))
        assertEquals("GENERIC_FAILURE", SmsErrorMapper.mapResultCode(0))
    }

    @Test
    fun sentEmittedOnlyAfterAllMultipartPartsSucceed() {
        val tracker = MultipartSendTracker()
        tracker.registerAttempt(logId = 10L, attemptId = 100L, totalParts = 3)

        assertNull(tracker.recordSentPart(100L, partIndex = 2, resultCode = SmsErrorMapper.RESULT_OK))
        assertNull(tracker.recordSentPart(100L, partIndex = 0, resultCode = SmsErrorMapper.RESULT_OK))

        // Duplicate part index is ignored.
        assertNull(tracker.recordSentPart(100L, partIndex = 0, resultCode = SmsErrorMapper.RESULT_OK))

        val completed =
            tracker.recordSentPart(100L, partIndex = 1, resultCode = SmsErrorMapper.RESULT_OK)
        assertEquals(
            AggregatedSmsResult(logId = 10L, attemptId = 100L, status = "sent", errorCode = null),
            completed,
        )
    }

    @Test
    fun anyFailedPartFailsWholeAttemptAndCleansDeliveryTracking() {
        val tracker = MultipartSendTracker()
        tracker.registerAttempt(logId = 11L, attemptId = 101L, totalParts = 3)

        assertNull(
            tracker.recordSentPart(
                101L,
                partIndex = 0,
                resultCode = SmsErrorMapper.RESULT_ERROR_NO_SERVICE,
            ),
        )
        assertNull(tracker.recordSentPart(101L, partIndex = 1, resultCode = SmsErrorMapper.RESULT_OK))

        val failed =
            tracker.recordSentPart(
                101L,
                partIndex = 2,
                resultCode = SmsErrorMapper.RESULT_ERROR_NULL_PDU,
            )
        assertEquals(
            AggregatedSmsResult(
                logId = 11L,
                attemptId = 101L,
                status = "failed",
                errorCode = "NO_SERVICE",
            ),
            failed,
        )

        // Delivery tracking should have been cleaned up on sent failure.
        assertNull(
            tracker.recordDeliveredPart(
                101L,
                partIndex = 0,
                resultCode = SmsErrorMapper.RESULT_OK,
            ),
        )
    }

    @Test
    fun deliveryEmittedOnlyWhenAllPartsDeliverSuccessfully() {
        val tracker = MultipartSendTracker()
        tracker.registerAttempt(logId = 12L, attemptId = 102L, totalParts = 2)

        assertNull(tracker.recordSentPart(102L, 0, SmsErrorMapper.RESULT_OK))
        assertEquals(
            "sent",
            tracker.recordSentPart(102L, 1, SmsErrorMapper.RESULT_OK)?.status,
        )

        assertNull(tracker.recordDeliveredPart(102L, 0, SmsErrorMapper.RESULT_OK))
        val delivered = tracker.recordDeliveredPart(102L, 1, SmsErrorMapper.RESULT_OK)
        assertEquals(
            AggregatedSmsResult(
                logId = 12L,
                attemptId = 102L,
                status = "delivered",
                errorCode = null,
            ),
            delivered,
        )
    }
}
