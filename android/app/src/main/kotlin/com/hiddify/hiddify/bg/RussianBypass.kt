package com.hiddify.hiddify.bg

/** The Flutter database owns the pattern and the exceptions the user unchecked. */
internal class RussianBypass private constructor(private val unchecked: Set<String>) {
    fun matches(pkg: String): Boolean = pkg.startsWith("ru.") && pkg !in unchecked

    companion object {
        fun from(bypassMode: Boolean, region: String?, off: Boolean, snapshot: String): RussianBypass? {
            if (!bypassMode || region != "ru" || off) return null
            val entries = snapshot.split(';')
            if (entries.first() != "ru.*") return null
            return RussianBypass(entries.drop(1).toSet())
        }
    }
}
