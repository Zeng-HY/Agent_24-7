package com.pocketagentdesk.teleply

import org.junit.Assert.*
import org.junit.Test

class GuideTest {
    @Test fun introductionOnlyBeforeFirstVisitOrLogin() {
        assertTrue(needsIntro(false, false))
        assertFalse(needsIntro(true, false))
        assertFalse(needsIntro(false, true))
    }

    @Test fun notificationExplanationRequiresMissingPermissionAndRealComputer() {
        assertTrue(needsNotice(false, false, false))
        assertFalse(needsNotice(true, false, false))
        assertFalse(needsNotice(false, true, false))
        assertFalse(needsNotice(false, false, true))
    }

    @Test fun firstBindingWaitsForExactlyOneReachableComputer() {
        val online = Computer("1", "", true)
        val offline = Computer("2", "", false)
        assertFalse(computerAppeared(emptyList()))
        assertTrue(computerAppeared(listOf(offline)))
        assertNull(firstComputer(emptyList(), false))
        assertNull(firstComputer(listOf(offline), false))
        assertNull(firstComputer(listOf(online, offline), false))
        assertNull(firstComputer(listOf(online), true))
        assertEquals(online, firstComputer(listOf(online), false))
    }

    @Test fun uploadsAcceptTheExactRelayLimit() {
        val limit = 64L * 1024 * 1024
        checkUploadSize(limit, false)
        assertThrows(IllegalArgumentException::class.java) { checkUploadSize(limit + 1, false) }
        checkUploadSize(20L * 1024 * 1024, true)
        assertThrows(IllegalArgumentException::class.java) { checkUploadSize(20L * 1024 * 1024 + 1, true) }
        assertThrows(IllegalArgumentException::class.java) { checkUploadSize(0, false) }
    }
}
