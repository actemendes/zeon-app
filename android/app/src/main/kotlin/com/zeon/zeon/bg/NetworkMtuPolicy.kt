package com.zeon.zeon.bg

/**
 * One limiter per VPN service, surviving replacement of the TUN and its session.
 * All deadlines are measured with elapsedRealtime, independent of wall clock changes.
 */
internal class NetworkMtuPolicy {
    data class Link(val handle: Long, val transport: String, val mtu: Int)

    private var pending: Link? = null
    private var pendingGeneration = 0L
    private var stableAfter = 0L
    private var lastRestart: Long? = null
    private var previousRestart: Long? = null

    // null: wait for a network change. Zero: ready after a final ownership check.
    @Synchronized
    fun waitMillis(generation: Long, applied: Int, link: Link?, now: Long): Long? {
        if (generation < pendingGeneration) return null
        if (generation != pendingGeneration) {
            pendingGeneration = generation
            pending = null
        }
        if (link == null || link.mtu !in 1280..9000 || applied <= 0 || applied == link.mtu) {
            pending = null
            return null
        }
        if (link != pending) {
            pending = link
            // Give a larger MTU more time: keeping smaller packets is normally safe.
            stableAfter = now + if (link.mtu < applied) 15_000L else 60_000L
        }
        var deadline = stableAfter
        lastRestart?.let { deadline = maxOf(deadline, it + 5 * 60_000L) }
        previousRestart?.let { deadline = maxOf(deadline, it + 30 * 60_000L) }
        return (deadline - now).coerceAtLeast(0L)
    }

    @Synchronized
    fun recordRestart(now: Long) {
        previousRestart = lastRestart
        lastRestart = now
        pending = null
    }
}
