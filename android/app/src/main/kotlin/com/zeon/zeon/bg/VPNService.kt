package com.zeon.zeon.bg
import android.util.Log

import com.zeon.zeon.Settings
import android.content.Intent
import android.content.pm.PackageManager.NameNotFoundException
import android.net.ProxyInfo
import android.net.VpnService
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import com.hiddify.core.libbox.Notification
import com.hiddify.core.libbox.PlatformInterface
import com.zeon.zeon.constant.PerAppProxyMode
import com.zeon.zeon.ktx.toIpPrefix
import com.hiddify.core.libbox.TunOptions
import java.net.DatagramSocket
import java.net.InetSocketAddress

class VPNService : VpnService(), PlatformInterfaceWrapper {

    companion object {
        private const val TAG = "A/VPNService"
    }

    private val service = BoxService(this, ::platformInterfaceForGeneration)
    private val socketProtectionLogs = SocketProtectionLogPolicy()

    private fun platformInterfaceForGeneration(generation: Long): PlatformInterface =
        GenerationBoundPlatformInterface(
            ownerGeneration = generation,
            delegate = this,
            openTunForOwner = ::openTun,
            controlSocketForOwner = ::autoDetectInterfaceControl,
        )

    override fun onCreate() {
        super.onCreate()
        VpnSessionCoordinator.event(
            "vpn_service_create",
            VpnSessionCoordinator.current(),
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) =
        service.onStartCommand(intent)

    override fun onBind(intent: Intent): IBinder {
        val binder = super.onBind(intent)
        if (binder != null) {
            return binder
        }
        return service.onBind(intent)
    }

    override fun onDestroy() {
        VpnSessionCoordinator.event(
            "vpn_service_destroy",
            service.currentSessionGeneration(),
        )
        try {
            service.onDestroy()
        } finally {
            super.onDestroy()
        }
    }

    override fun onRevoke() {
        service.onRevoke()
    }

    override fun autoDetectInterfaceControl(fd: Int) {
        error("VPN core callbacks require a generation-bound platform interface")
    }

    private fun autoDetectInterfaceControl(ownerGeneration: Long, fd: Int) {
        val protected = protect(fd)
        socketProtectionLogs.record(
            ownerGeneration,
            VpnSessionCoordinator.current(),
            protected,
            SystemClock.elapsedRealtime(),
        )?.let { emission ->
            VpnSessionCoordinator.event(
                if (!emission.success || emission.initial) "protect_result" else "protect_success_summary",
                ownerGeneration,
                "source=core_socket success=${emission.success} count=${emission.count} window_ms=${emission.windowMillis}",
                if (emission.success) Log.INFO else Log.ERROR,
            )
        }
        if (!protected) {
            error("android: VpnService.protect failed for core socket")
        }
    }

    var systemProxyAvailable = false
    var systemProxyEnabled = false
    fun addIncludePackage(builder: Builder, packageName: String) {
        if (packageName == this.packageName) { 
            return
        }
        try {     
            builder.addAllowedApplication(packageName)
        } catch (e: NameNotFoundException) {
        }
    }

    fun addExcludePackage(builder: Builder, packageName: String) {
        try {     
            builder.addDisallowedApplication(packageName)
        } catch (e: NameNotFoundException) {
        }
    }

    override fun openTun(options: TunOptions): Int {
        error("VPN core callbacks require a generation-bound platform interface")
    }

    private fun openTun(ownerGeneration: Long, options: TunOptions): Int {
        VpnSessionCoordinator.event("tun_open_requested", ownerGeneration)
        // Reject stale callbacks before Builder.establish() can create or
        // replace a platform VPN descriptor. BoxService repeats the check when
        // handing off the established descriptor to close the race window.
        service.requireTunCallbackSession(ownerGeneration)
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
            .setSession("zeon")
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
        var hasInet6Address = false
        while (inet6Address.hasNext()) {
            val address = inet6Address.next()
            builder.addAddress(address.address(), address.prefix())
            hasInet6Address = true
        }

        if (options.autoRoute) {
            builder.addDnsServer(options.dnsServerAddress.value)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val inet4RouteAddress = options.inet4RouteAddress
                if (inet4RouteAddress.hasNext()) {
                    while (inet4RouteAddress.hasNext()) {
                        builder.addRoute(inet4RouteAddress.next().toIpPrefix())
                    }
                } else {
                    builder.addRoute("0.0.0.0", 0)
                }

                // Do not synthesize a catch-all IPv6 route when the core did
                // not configure an IPv6 TUN address (IPv4-only mode).
                if (shouldInstallIpv6Routes(hasInet6Address)) {
                    val inet6RouteAddress = options.inet6RouteAddress
                    if (inet6RouteAddress.hasNext()) {
                        while (inet6RouteAddress.hasNext()) {
                            builder.addRoute(inet6RouteAddress.next().toIpPrefix())
                        }
                    } else {
                        builder.addRoute("::", 0)
                    }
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

            if (Settings.perAppProxyEnabled) {
                if (Settings.hasPerAppProxyConflict) {
                    Log.e(TAG, "Per-app proxy include/exclude lists are both populated; applying only active mode: ${Settings.perAppProxyMode}")
                }
                val appList = Settings.perAppProxyList
                if (Settings.perAppProxyMode == PerAppProxyMode.INCLUDE) {
                    appList.forEach {
                        addIncludePackage(builder,it)
                    }
//                    addIncludePackage(builder,packageName)
                } else {
                    appList.forEach {
                        addExcludePackage(builder,it)
                    }
                    addExcludePackage(builder,packageName)
                }
            } else {
                val includePackage = options.includePackage
                if (includePackage.hasNext()) {
                    while (includePackage.hasNext()) {
                        addIncludePackage(builder,includePackage.next())
                    }
                    //                    addIncludePackage(builder,packageName)
                }else {
                    val excludePackage = options.excludePackage
                    if (excludePackage.hasNext()) {
                        while (excludePackage.hasNext()) {
                            addExcludePackage(builder, excludePackage.next())
                        }
                    }

                    addExcludePackage(builder, packageName)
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
        return service.openTun(ownerGeneration, pfd, options.mtu) {
            verifyPlatformProtect(ownerGeneration)
        }
    }

    private fun verifyPlatformProtect(generation: Long) {
        DatagramSocket(null).use { socket ->
            socket.bind(InetSocketAddress(0))
            val protected = protect(socket)
            VpnSessionCoordinator.event(
                "protect_result",
                generation,
                "source=post_tun_probe success=$protected",
                if (protected) Log.INFO else Log.ERROR,
            )
            if (!protected) {
                error("android: post-TUN VpnService.protect self-check failed")
            }
        }
    }

//    override fun writeLog(message: String) = service.writeLog(message)

    override fun sendNotification(notification: Notification) {
//        service.sendNotification(notification)
    }
}
