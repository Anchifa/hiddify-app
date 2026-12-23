package com.hiddify.hiddify.bg

/** Return true only if Android accepted at least one package. Visit every eligible app. */
internal fun addAllowedApps(
    apps: Iterable<String>,
    requiredBypass: Set<String>,
    tryAdd: (String) -> Boolean,
): Boolean {
    var added = false
    for (app in apps) {
        if (app !in requiredBypass && tryAdd(app)) added = true
    }
    return added
}
