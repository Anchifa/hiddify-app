package com.hiddify.hiddify.bg
import android.util.Log

import com.hiddify.hiddify.Application
import com.hiddify.hiddify.R
import com.hiddify.hiddify.Settings
import android.content.Intent
import android.content.pm.PackageManager.NameNotFoundException
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import com.hiddify.core.libbox.Libbox
import com.hiddify.core.libbox.Notification
import com.hiddify.hiddify.constant.PerAppProxyMode
import com.hiddify.hiddify.ktx.toIpPrefix
import com.hiddify.core.libbox.TunOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext

class VPNService : VpnService(), PlatformInterfaceWrapper {

    companion object {
        private const val TAG = "A/VPNService"
    }

    private val service = BoxService(this, this)

    override fun onCreate() {
        Application.initialize(this)
        super.onCreate()
        service.onCreate()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Always-on VPN: Android starts the service by itself (at boot, or after the process was
        // killed), with no app to start the core over gRPC; its intent has no EXTRA_START_CORE,
        // which is a start of the core (see BoxService.EXTRA_START_CORE).
        if (intent?.action == VpnService.SERVICE_INTERFACE) {
            Log.i(TAG, "started by always-on VPN")
        }
        return service.onStartCommand(intent)
    }

    override fun onBind(intent: Intent): IBinder {
        val binder = super.onBind(intent)
        if (binder != null) {
            return binder
        }
        return service.onBind(intent)
    }

    private val installHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val pendingInstalls = mutableSetOf<String>()
    private val refreshRouting = Runnable {
        // An installation can arrive after openTun has already scanned the device.
        // Leave it pending until this start finishes, then check it again.
        if (service.routingStarting) return@Runnable
        val rule = Settings.russianBypass
        if (rule != null && pendingInstalls.any(rule::matches)) service.refreshAppRouting()
        pendingInstalls.clear()
    }

    // Package broadcasts arrive on the main thread. Batch a burst of installs into one reconnect.
    fun onBypassAppInstalled(pkg: String) {
        pendingInstalls.add(pkg)
        schedulePendingInstalls()
    }

    fun schedulePendingInstalls() {
        if (pendingInstalls.isEmpty()) return
        installHandler.removeCallbacks(refreshRouting)
        installHandler.postDelayed(refreshRouting, 750L)
    }

    override fun onDestroy() {
        installHandler.removeCallbacks(refreshRouting)
        pendingInstalls.clear()
        service.onDestroy()
    }

    override fun onRevoke() {
        runBlocking {
            withContext(Dispatchers.Main) {
                service.onRevoke()
            }
        }
    }

    override fun autoDetectInterfaceControl(fd: Int) {
        protect(fd)
    }

    /** The kill switch's blocking TUN, while it is up (KillSwitch.block). */
    @Volatile
    private var blockFd: ParcelFileDescriptor? = null

    /** Puts the blocking TUN up, in place of any other; false when Android refuses it. */
    fun blockAll(): Boolean {
        if (prepare(this) != null) return false
        val pfd = try {
            KillSwitch.block(this, Settings.killSwitchAllowLan)
        } catch (e: Exception) {
            Log.e(TAG, "kill switch: cannot block", e)
            null
        } ?: return false
        val old = blockFd
        blockFd = pfd
        old?.close()
        Log.i(TAG, "kill switch: traffic blocked")
        return true
    }

    /** Takes the blocking TUN down; the TUN that replaced it, if any, stays. */
    fun releaseBlock() {
        blockFd?.let {
            blockFd = null
            it.close()
            Log.i(TAG, "kill switch: block released")
        }
    }

    val blocking: Boolean get() = blockFd != null

    var systemProxyAvailable = false
    var systemProxyEnabled = false
    private fun addIncludePackage(builder: Builder, packageName: String): Boolean {
        if (packageName == this.packageName) return false
        return try {
            builder.addAllowedApplication(packageName)
            true
        } catch (_: NameNotFoundException) {
            false
        }
    }

    private fun applyAppAllowlist(builder: Builder, apps: Iterable<String>, requiredBypass: Set<String>) {
        if (!addAllowedApps(apps, requiredBypass) { addIncludePackage(builder, it) }) {
            // Android treats an empty allowlist as "all apps", even without required exclusions.
            // Restrict it to Trail itself. If this fails, do not establish an unrestricted TUN.
            builder.addAllowedApplication(packageName)
        }
    }

    fun addExcludePackage(builder: Builder, packageName: String) {
        try {     
            Log.d("VpnService","Excluding $packageName")
            builder.addDisallowedApplication(packageName)
        } catch (e: NameNotFoundException) {
        }
    }

    override fun openTun(options: TunOptions): Int {
        var hasPermission = false
        for (i in 0 until 20) {
            if (prepare(this) != null) {
                Log.w("VPN", "android: missing vpn permission")
            } else {
                hasPermission = true
                break
            }
            Thread.sleep(50)
        }

        if (!hasPermission) {
             error("android: missing vpn permission")
    }
//        service.fileDescriptor?.close()

        val builder = Builder()
            .setSession(getString(R.string.app_name))
            .setMtu(options.mtu)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setMetered(false)
        }

        val inet4Address = options.inet4Address
        while (inet4Address.hasNext()) {
            val address = inet4Address.next()
            builder.addAddress(address.address(), address.prefix())
        }

        val inet6Address = options.inet6Address
        while (inet6Address.hasNext()) {
            val address = inet6Address.next()
            builder.addAddress(address.address(), address.prefix())
        }

        if (options.autoRoute) {
            if (options.dnsMode.value != Libbox.DNSModeDisabled) {
                val dnsServerAddress = options.dnsServerAddress
                while (dnsServerAddress.hasNext()) {
                    builder.addDnsServer(dnsServerAddress.next())
                }
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val inet4RouteAddress = options.inet4RouteAddress
                if (inet4RouteAddress.hasNext()) {
                    while (inet4RouteAddress.hasNext()) {
                        builder.addRoute(inet4RouteAddress.next().toIpPrefix())
                    }
                } else {
                    builder.addRoute("0.0.0.0", 0)
                }

                val inet6RouteAddress = options.inet6RouteAddress
                if (inet6RouteAddress.hasNext()) {
                    while (inet6RouteAddress.hasNext()) {
                        builder.addRoute(inet6RouteAddress.next().toIpPrefix())
                    }
                } else {
                    builder.addRoute("::", 0)
                }

                val inet4RouteExcludeAddress = options.inet4RouteExcludeAddress
                while (inet4RouteExcludeAddress.hasNext()) {
                    builder.excludeRoute(inet4RouteExcludeAddress.next().toIpPrefix())
                }

                val inet6RouteExcludeAddress = options.inet6RouteExcludeAddress
                while (inet6RouteExcludeAddress.hasNext()) {
                    builder.excludeRoute(inet6RouteExcludeAddress.next().toIpPrefix())
                }
            } else {
                val inet4RouteAddress = options.inet4RouteRange
                if (inet4RouteAddress.hasNext()) {
                    while (inet4RouteAddress.hasNext()) {
                        val address = inet4RouteAddress.next()
                        builder.addRoute(address.address(), address.prefix())
                    }
                }

                val inet6RouteAddress = options.inet6RouteRange
                if (inet6RouteAddress.hasNext()) {
                    while (inet6RouteAddress.hasNext()) {
                        val address = inet6RouteAddress.next()
                        builder.addRoute(address.address(), address.prefix())
                    }
                }
            }

            val requiredBypass = Settings.requiredBypassApps
            if (Settings.perAppProxyEnabled) {
                val appList = Settings.perAppProxyList
                if (Settings.perAppProxyMode == PerAppProxyMode.INCLUDE) {
                    applyAppAllowlist(builder, appList, requiredBypass)
                } else {
                    // Also covers installs while the process was dead or started from the tile.
                    val excluded = appList.toMutableSet()
                    Settings.russianBypass?.let { rule ->
                        @Suppress("DEPRECATION")
                        for (app in packageManager.getInstalledApplications(0)) {
                            if (rule.matches(app.packageName)) excluded.add(app.packageName)
                        }
                    }
                    (excluded + requiredBypass + packageName).forEach {
                        addExcludePackage(builder, it)
                    }
                }
            } else {
                val includePackage = options.includePackage
                if (includePackage.hasNext()) {
                    val apps = buildList {
                        while (includePackage.hasNext()) add(includePackage.next())
                    }
                    applyAppAllowlist(builder, apps, requiredBypass)
                } else {
                    val excludePackage = options.excludePackage
                    val apps = buildSet {
                        while (excludePackage.hasNext()) add(excludePackage.next())
                        addAll(requiredBypass)
                        add(packageName)
                    }
                    apps.forEach { addExcludePackage(builder, it) }
                }
            }
        }

        if (options.isHTTPProxyEnabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            systemProxyAvailable = true
            systemProxyEnabled = Settings.systemProxyEnabled
            if (systemProxyEnabled) builder.setHttpProxy(
                ProxyInfo.buildDirectProxy(
                    options.httpProxyServer, options.httpProxyServerPort
                )
            )
        } else {
            systemProxyAvailable = false
            systemProxyEnabled = false
        }

        val pfd = builder.establish() ?: error("android: the application is not prepared or is revoked")
        // the core's TUN has replaced the kill switch's: nothing was let out in between
        releaseBlock()
        service.fileDescriptor = pfd
        return pfd.fd
    }

//    override fun writeLog(message: String) = service.writeLog(message)

    override fun sendNotification(notification: Notification) {
//        service.sendNotification(notification)
    }

    override fun cancelNotification(identifier: String, typeID: Int) = service.cancelNotification(identifier, typeID)
}