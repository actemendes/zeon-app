package test.com.zeon.zeon.bg

import com.zeon.zeon.bg.NetworkMtuPolicy
import com.zeon.zeon.bg.NetworkMtuPolicy.Link

class NetworkMtuPolicyTest {
    private val cellular = Link(10L, "cellular", 1380)
    private val wifi = Link(11L, "wifi", 1500)

    fun duplicateCallbacksDoNotExtendStabilityWindow() {
        val policy = NetworkMtuPolicy()
        check(policy.waitMillis(1L, 1500, cellular, 0L) == 15_000L)
        check(policy.waitMillis(1L, 1500, cellular.copy(), 14_999L) == 1L)
        check(policy.waitMillis(1L, 1500, cellular, 15_000L) == 0L)
        check(policy.waitMillis(1L, 1380, wifi, 16_000L) == 60_000L)
        check(policy.waitMillis(1L, 1380, wifi, 75_999L) == 1L)
        check(policy.waitMillis(1L, 1380, wifi, 76_000L) == 0L)
    }

    fun missingUnchangedAndInvalidLinksCancelPendingChange() {
        for (interruption in listOf(null, wifi, cellular.copy(mtu = 1279), wifi.copy(mtu = 9001))) {
            val policy = NetworkMtuPolicy()
            check(policy.waitMillis(1L, 1500, cellular, 0L) == 15_000L)
            check(policy.waitMillis(1L, 1500, interruption, 14_000L) == null)
            check(policy.waitMillis(1L, 1500, cellular, 15_000L) == 15_000L)
        }
        val policy = NetworkMtuPolicy()
        check(policy.waitMillis(1L, 0, cellular, 0L) == null)
        check(policy.waitMillis(1L, 1500, cellular.copy(mtu = 1280), 0L) == 15_000L)
        check(policy.waitMillis(1L, 1500, wifi.copy(mtu = 9000), 0L) == 60_000L)
    }

    fun handoffsAndNewSessionsRestartStabilityWindow() {
        val policy = NetworkMtuPolicy()
        val next = cellular.copy(handle = 12L)
        check(policy.waitMillis(1L, 1500, cellular, 0L) == 15_000L)
        check(policy.waitMillis(1L, 1500, next, 14_000L) == 15_000L)
        check(policy.waitMillis(1L, 1500, next.copy(mtu = 1400), 28_000L) == 15_000L)
        check(policy.waitMillis(2L, 1500, next.copy(mtu = 1400), 42_000L) == 15_000L)
        check(policy.waitMillis(1L, 1500, null, 56_000L) == null)
        check(policy.waitMillis(2L, 1500, next.copy(mtu = 1400), 57_000L) == 0L)
    }

    fun repeatedTowerChangesWithSameMtuNeverRestart() {
        val policy = NetworkMtuPolicy()
        repeat(300) { index ->
            val link = cellular.copy(handle = 100L + index)
            check(policy.waitMillis(1L, 1380, link, index * 10_000L) == null)
        }
    }

    fun cooldownSurvivesSessionReplacementAndOverlapsStabilization() {
        val policy = NetworkMtuPolicy()
        check(policy.waitMillis(1L, 1500, cellular, 0L) == 15_000L)
        check(policy.waitMillis(1L, 1500, cellular, 15_000L) == 0L)
        policy.recordRestart(15_000L)
        check(policy.waitMillis(2L, 1380, wifi, 16_000L) == 299_000L)
        check(policy.waitMillis(2L, 1380, wifi, 314_999L) == 1L)
        check(policy.waitMillis(2L, 1380, wifi, 315_000L) == 0L)
    }

    fun briefWifiDuringCooldownCannotCauseDelayedRestart() {
        val policy = NetworkMtuPolicy()
        policy.recordRestart(0L)
        check(policy.waitMillis(2L, 1380, wifi, 10_000L) == 290_000L)
        check(policy.waitMillis(2L, 1380, cellular, 20_000L) == null)
        check(policy.waitMillis(2L, 1380, wifi, 295_000L) == 60_000L)
        check(policy.waitMillis(2L, 1380, wifi, 300_000L) == 55_000L)
    }

    fun rollingHalfHourAllowsOnlyTwoRestarts() {
        val policy = NetworkMtuPolicy()
        policy.recordRestart(0L)
        policy.recordRestart(300_000L)
        check(policy.waitMillis(3L, 1500, cellular, 600_000L) == 1_200_000L)
        check(policy.waitMillis(3L, 1500, cellular, 1_799_999L) == 1L)
        check(policy.waitMillis(3L, 1500, cellular, 1_800_000L) == 0L)
        policy.recordRestart(1_800_000L)
        check(policy.waitMillis(4L, 1380, wifi, 1_801_000L) == 299_000L)
        check(policy.waitMillis(4L, 1380, wifi, 2_100_000L) == 0L)
    }
}
