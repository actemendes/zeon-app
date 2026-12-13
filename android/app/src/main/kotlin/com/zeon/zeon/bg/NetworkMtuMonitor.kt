package com.zeon.zeon.bg

import android.net.NetworkCapabilities
import android.os.Build
import android.os.SystemClock
import com.zeon.zeon.Application
import java.net.NetworkInterface
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.withTimeoutOrNull

/** Event-driven and scoped to one ActiveSession. No polling while the link is stable. */
internal class NetworkMtuMonitor {
    private val events = Channel<Unit>(Channel.CONFLATED)
    private val started = AtomicBoolean()

    @Volatile
    var applied = 0

    fun changed() {
        events.trySend(Unit)
    }

    // Resolve the physical default network selected by the existing Android
    // underlay monitor. activeNetwork can be our own VPN after establishment.
    fun currentLink(): NetworkMtuPolicy.Link? = runCatching {
        val network = DefaultNetworkMonitor.defaultNetwork ?: return null
        val connectivity = Application.connectivity
        val caps = connectivity.getNetworkCapabilities(network) ?: return null
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ||
            !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) ||
            !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) ||
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_CAPTIVE_PORTAL)
        ) return null
        val transport = when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> return null
        }
        val link = connectivity.getLinkProperties(network) ?: return null
        val name = link.interfaceName ?: return null
        val mtu = runCatching { NetworkInterface.getByName(name)?.mtu }.getOrNull()
            ?.takeIf { it in 1280..9000 }
            ?: if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) link.mtu else 0
        if (mtu !in 1280..9000 || network != DefaultNetworkMonitor.defaultNetwork) return null
        NetworkMtuPolicy.Link(network.networkHandle, transport, mtu)
    }.getOrNull()

    suspend fun watch(
        generation: Long,
        policy: NetworkMtuPolicy,
        isCurrent: () -> Boolean,
        onStableChange: suspend (NetworkMtuPolicy.Link) -> Unit,
    ) {
        if (!started.compareAndSet(false, true)) return
        while (isCurrent()) {
            val link = currentLink()
            val wait = policy.waitMillis(generation, applied, link, SystemClock.elapsedRealtime())
            when {
                wait == null -> events.receive()
                wait > 0 -> withTimeoutOrNull(wait) { events.receive() }
                link != null -> {
                    // A rejected plan (e.g. manual MTU) must not cause a retry loop.
                    onStableChange(link)
                    events.receive()
                }
            }
        }
    }
}
