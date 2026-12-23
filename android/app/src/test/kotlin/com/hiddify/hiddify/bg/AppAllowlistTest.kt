package com.hiddify.hiddify.bg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AppAllowlistTest {
    @Test fun emptyListWithoutRequiredExclusionsNeedsFallback() {
        assertFalse(addAllowedApps(emptyList(), emptySet()) { error("unexpected package") })
    }

    @Test fun removedAppsNeedFallback() {
        assertFalse(addAllowedApps(listOf("gone"), emptySet()) { false })
    }

    @Test fun onlyRequiredExclusionsNeedFallback() {
        assertFalse(addAllowedApps(listOf("bank"), setOf("bank")) { error("excluded package") })
    }

    @Test fun addsAllEligibleAppsEvenAfterFirstSuccess() {
        val added = mutableListOf<String>()
        val success = addAllowedApps(listOf("first", "bank", "second", "gone"), setOf("bank")) {
            it != "gone" && added.add(it)
        }
        assertTrue(success)
        assertEquals(listOf("first", "second"), added)
    }
}
