package com.hiddify.hiddify.bg

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RussianBypassTest {
    @Test fun onlyPackagesWithTheExactPrefixMatch() {
        val rule = RussianBypass.from(true, "ru", false, "ru.*")!!
        assertTrue(rule.matches("ru.example.app"))
        assertFalse(rule.matches("rux.example"))
        assertFalse(rule.matches("com.example.ru"))
    }

    @Test fun preservesUncheckedPackagesOnReinstall() {
        val rule = RussianBypass.from(true, "ru", false, "ru.*;ru.a;ru.b")!!
        assertFalse(rule.matches("ru.a"))
        assertFalse(rule.matches("ru.b"))
        assertTrue(rule.matches("ru.b.other"))
    }

    @Test fun requiresEnabledBypassAndActiveRussianPattern() {
        assertNull(RussianBypass.from(false, "ru", false, "ru.*"))
        assertNull(RussianBypass.from(true, "ru", true, "ru.*"))
        assertNull(RussianBypass.from(true, null, false, "ru.*"))
        assertNull(RussianBypass.from(true, "ir", false, "ru.*"))
        assertNull(RussianBypass.from(true, "ru", false, ""))
    }
}
