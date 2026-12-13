package balancer

import (
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	C "github.com/sagernet/sing-box/constant"
)

func TestSmartActiveUnfinishedActiveIsNotAnOutage(t *testing.T) {
	for _, mode := range []string{"completed_batch", "user_refresh"} {
		t.Run(mode, func(t *testing.T) {
			s := newSmartActiveForTest()
			s.evidence["candidate"] = &smartEvidence{successStreak: 3}
			h := histories(currentGenerationCheckingHistory(4), currentGenerationHealthyHistory(4, 21))
			if s.updateOutboundsInfo(h, mode, 4) || s.Now() != "active" ||
				s.LastDecision().reason != "current_temporarily_kept_during_refresh" {
				t.Fatalf("pending route was treated as failed: %+v", s.LastDecision())
			}
			h["active"] = currentGenerationFailedHistory(4, urltest.ErrorTypeTimeout)
			if !s.updateOutboundsInfo(h, mode, 4) || s.Now() != "candidate" {
				t.Fatalf("terminal failure did not release route: %+v", s.LastDecision())
			}
		})
	}
}

func TestSmartActiveHoldsAcrossDifferentChallengersButNotFailures(t *testing.T) {
	for _, mode := range []string{"hold", "expired", "outage"} {
		t.Run(mode, func(t *testing.T) {
			s := newSmartActiveWithTags("a", "b", "c")
			s.active, s.bootstrap, s.confirmed = s.outbounds[0], false, true
			s.evidence["b"] = &smartEvidence{successStreak: 2}
			s.evidence["c"] = &smartEvidence{successStreak: 2}
			h := map[string]*adapter.URLTestHistory{
				"a": currentGenerationHealthyHistory(3, 350),
				"b": currentGenerationHealthyHistory(3, 190),
				"c": currentGenerationCheckingHistory(3),
			}
			if !s.UpdateOutboundsInfoForCompletedBatch(h, 3) || s.Now() != "b" {
				t.Fatalf("initial material improvement rejected: %+v", s.LastDecision())
			}
			h["c"] = currentGenerationHealthyHistory(3, 50)
			switch mode {
			case "expired":
				s.lastSwitchAt = time.Now().Add(-2*time.Minute - time.Second)
			case "outage":
				h["b"] = currentGenerationFailedHistory(3, urltest.ErrorTypeTLSHandshakeFailed)
			}
			changed := s.UpdateOutboundsInfoForCompletedBatch(h, 3)
			if mode == "hold" {
				if changed || s.Now() != "b" || s.LastDecision().reason != "active_upgrade_hold" {
					t.Fatalf("third route bypassed hold: %+v", s.LastDecision())
				}
			} else if !changed || s.Now() != "c" {
				t.Fatalf("unnecessary hold: %+v", s.LastDecision())
			}
		})
	}
}

func TestSmartActiveScoreAndLatencyBoundaries(t *testing.T) {
	for _, tc := range []struct {
		label    string
		from, to uint16
		want     bool
	}{
		{"one millisecond across score bucket", 151, 150, false},
		{"29 ms plus 15 points", 170, 141, false},
		{"30 ms plus 15 points", 170, 140, true},
		{"79 ms within same bucket", 240, 161, false},
		{"80 ms within same bucket", 240, 160, true},
	} {
		t.Run(tc.label, func(t *testing.T) {
			s := newSmartActiveForTest()
			h := histories(healthyHistory(tc.from), healthyHistory(tc.to))
			for _, state := range []string{"GOOD", "SUSPECT"} {
				got, why := s.significantSmartActiveAdvantage("active", "candidate", h, state, 1)
				if got != tc.want {
					t.Fatalf("state=%s got=%v reason=%s", state, got, why)
				}
			}
		})
	}
}

func TestSmartActiveLiveProbeRetainsVerifiedIPv6InSameGeneration(t *testing.T) {
	s := newSmartActiveForTest()
	s.ipv6Mode = C.DomainStrategyPreferIPv6
	h := histories(ipv6History(80, true), ipv6History(90, true))
	s.UpdateOutboundsInfo(h)
	for i := 0; i < 3; i++ {
		probe := currentGenerationHealthyHistory(1, 80)
		probe.Time = time.Now().Add(time.Duration(i+1) * time.Second)
		if u := s.UpdateActiveProbe("active", probe, h); u.changed || s.Now() != "active" {
			t.Fatalf("active-only probe lost IPv6 evidence: %+v", s.LastDecision())
		}
	}
}
