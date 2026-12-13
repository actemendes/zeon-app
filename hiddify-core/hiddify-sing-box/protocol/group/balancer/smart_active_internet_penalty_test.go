package balancer

import (
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/monitoring"
	"github.com/sagernet/sing-box/common/urltest"
	C "github.com/sagernet/sing-box/constant"
)

func internetOnlyHistory(delay uint16) *adapter.URLTestHistory {
	h := healthyHistory(delay)
	h.InternetDelay = delay
	return h
}

func TestSmartActiveInternetOnlyStartupRanking(t *testing.T) {
	for _, tc := range []struct {
		name       string
		otherDelay uint16
		want       string
	}{
		{"only reachable server", 0, "active"},
		{"API reachable at equal delay", 70, "candidate"},
		{"faster internet-only server can win", 350, "active"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			strategy := newSmartActiveWithTags("active", "candidate")
			other := failedHistory(urltest.ErrorTypeTimeout)
			if tc.otherDelay > 0 {
				other = healthyHistory(tc.otherDelay)
			}
			h := internetOnlyHistory(70)
			h.HealthScore = 85 // Monitoring has already scored this sample.
			if got := getHealthScore("active", h); got != 85 {
				t.Fatalf("internet-only score = %d, want a single 15-point penalty", got)
			}
			strategy.UpdateOutboundsInfoForCompletedBatch(histories(h, other), smartActiveTestGeneration)
			requireDecision(t, strategy, "confirm", tc.want)
		})
	}
}

func TestSmartActiveInternetOnlyEligibilityUsesBaseScore(t *testing.T) {
	strategy := newSmartActiveWithTags("active", "candidate")
	h := internetOnlyHistory(500) // 40 before evidence and connectivity penalties.
	h.VolatilityPenalty = 5
	if got := getHealthScore("candidate", h); got != 35-monitoring.InternetOnlyPenalty {
		t.Fatalf("unexpected ranking score at base eligibility boundary: %d", got)
	}
	if !strategy.cleanCompletedProbe("candidate", h) {
		t.Fatal("eligible internet-only result did not count as fresh evidence")
	}
	strategy.UpdateOutboundsInfo(histories(failedHistory(urltest.ErrorTypeTimeout), h))
	requireDecision(t, strategy, "confirm", "candidate")

	h.VolatilityPenalty++
	if strategy.candidateStatus("candidate", h, smartActiveTestGeneration).ok || strategy.cleanCompletedProbe("candidate", h) {
		t.Fatal("base score below 35 bypassed the normal eligibility threshold")
	}
}

func TestSmartActiveInternetOnlyFailoverAfterConfirmedOutage(t *testing.T) {
	strategy := newSmartActiveForTest()
	history := histories(healthyHistory(70), internetOnlyHistory(120))
	strategy.UpdateOutboundsInfo(history)
	at := time.Now()
	first := strategy.UpdateActiveProbe("active", failedActiveProbe(at), history)
	second := strategy.UpdateActiveProbe("active", failedActiveProbe(at.Add(time.Millisecond)), history)
	if !first.retry || first.changed || !second.changed || strategy.Now() != "candidate" {
		t.Fatalf("first=%+v second=%+v active=%s", first, second, strategy.Now())
	}
}

func TestSmartActiveInternetOnlyLiveProbeIsNotAnOutage(t *testing.T) {
	strategy := newSmartActiveForTest()
	history := histories(internetOnlyHistory(70), healthyHistory(350))
	strategy.UpdateOutboundsInfo(history)
	at := time.Now()
	for i := 0; i < 2; i++ {
		probe := internetOnlyHistory(70)
		probe.Time = at.Add(time.Duration(i) * time.Second)
		if activeProbeHardFailure(probe) {
			t.Fatal("a verified Cloudflare response was treated as a hard failure")
		}
		update := strategy.UpdateActiveProbe("active", probe, history)
		if update.retry || update.changed || update.refreshCandidates || strategy.Now() != "active" {
			t.Fatalf("probe %d caused a spurious recovery: %+v", i, update)
		}
	}
}

func TestSmartActiveInternetOnlyYieldsToConsistentlyBetterAPIPath(t *testing.T) {
	strategy := newSmartActiveForTest()
	history := histories(internetOnlyHistory(200), healthyHistory(70))
	if strategy.UpdateOutboundsInfo(history) {
		t.Fatal("one observation triggered a proactive switch")
	}
	advanceCompletedProbe(history)
	strategy.UpdateOutboundsInfo(history)
	requireDecision(t, strategy, "switch", "candidate")
}

func TestSmartActiveInternetOnlyStillRequiresIPv6Proof(t *testing.T) {
	strategy := newIPv6SmartActive(C.DomainStrategyIPv6Only)
	h := ipv6History(70, true)
	h.InternetDelay = h.Delay
	h.IPv6TargetSuccess = 1
	history := map[string]*adapter.URLTestHistory{"fast-v4": h, "slower-v6": ipv6History(200, false)}
	strategy.UpdateOutboundsInfoForCompletedBatch(history, smartActiveTestGeneration)
	requireDecision(t, strategy, "wait", "")
	h.IPv6TargetSuccess = h.IPv6TargetCount
	strategy.UpdateOutboundsInfoForCompletedBatch(history, smartActiveTestGeneration)
	requireDecision(t, strategy, "confirm", "fast-v4")
}

func TestSmartActiveInternetOnlyHonorsCandidateGates(t *testing.T) {
	strategy := newSmartActiveForTest()
	for name, invalidate := range map[string]func(*adapter.URLTestHistory){
		"cached":     func(h *adapter.URLTestHistory) { h.IsFromCache = true },
		"incomplete": func(h *adapter.URLTestHistory) { h.CombinedReady = false },
		"stale":      func(h *adapter.URLTestHistory) { h.CheckGeneration++ },
		"blocked":    func(h *adapter.URLTestHistory) { h.PolicyPenalty = 50 },
		"unhealthy":  func(h *adapter.URLTestHistory) { h.DegradationPoints = 75 },
	} {
		t.Run(name, func(t *testing.T) {
			h := internetOnlyHistory(70)
			invalidate(h)
			if strategy.candidateStatus("candidate", h, smartActiveTestGeneration).ok {
				t.Fatalf("internet-only result bypassed %s gate", name)
			}
		})
	}
}
