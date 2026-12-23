package com.hiddify.hiddify.bg

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.hiddify.hiddify.Settings

class AppChangeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_PACKAGE_ADDED || intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)) return
        val pkg = intent.data?.schemeSpecificPart ?: return
        val vpn = BoxService.activePlatformInterface as? VPNService ?: return
        if (pkg != context.packageName && Settings.russianBypass?.matches(pkg) == true) {
            vpn.onBypassAppInstalled(pkg)
        }
    }
}
