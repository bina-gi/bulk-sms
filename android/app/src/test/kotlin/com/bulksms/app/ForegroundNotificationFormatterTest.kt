package com.bulksms.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ForegroundNotificationFormatterTest {
    @Test
    fun fallsBackToDefaultsForBlankTitleAndText() {
        val spec = ForegroundNotificationFormatter.normalize(
            title = "   ",
            text = null,
            progress = null,
            max = null,
        )

        assertEquals(ForegroundNotificationFormatter.DEFAULT_TITLE, spec.title)
        assertEquals(ForegroundNotificationFormatter.DEFAULT_TEXT, spec.text)
        assertNull(spec.progress)
        assertNull(spec.max)
    }

    @Test
    fun clampsProgressAndIgnoresInvalidBounds() {
        val clamped = ForegroundNotificationFormatter.normalize(
            title = "Campaign",
            text = "Sending 15 / 10",
            progress = 15,
            max = 10,
        )
        assertEquals(10, clamped.progress)
        assertEquals(10, clamped.max)

        val noMax = ForegroundNotificationFormatter.normalize(
            title = "Campaign",
            text = "Preparing",
            progress = 5,
            max = 0,
        )
        assertNull(noMax.progress)
        assertNull(noMax.max)

        val negativeProgress = ForegroundNotificationFormatter.normalize(
            title = "Campaign",
            text = "Preparing",
            progress = -1,
            max = 10,
        )
        assertNull(negativeProgress.progress)
        assertEquals(10, negativeProgress.max)
    }
}
