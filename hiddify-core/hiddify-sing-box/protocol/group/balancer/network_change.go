package balancer

import (
	"time"

	"github.com/sagernet/sing-box/adapter"
)

var _ adapter.InterfaceUpdateListener = (*Balancer)(nil)

// InterfaceUpdated is called by NetworkManager after an underlying interface
// change. Keep forwarding on the current tag until a new batch is verified.
func (s *Balancer) InterfaceUpdated() {
	if s.options.Strategy != StrategySmartActiveAuto || s.monitor == nil {
		return
	}
	s.strategyUpdate.Lock()
	defer s.strategyUpdate.Unlock()
	strategy, ok := s.strategyFn.(*SmartActive)
	if !ok || s.activeMonitorCtx.Err() != nil || !sessionGenerationMatches(s.sessionGeneration) {
		return
	}
	now := time.Now()
	through := s.monitor.RequestNetworkRefresh(strategy.Now())
	if through == 0 {
		return
	}
	strategy.networkChanged(now, through)
	s.failedActiveRefreshPending = false
	s.signalActiveMonitor()
}

// Old scores, probe streaks and cooldowns describe a different link. Keep the
// same strategy object and active tag so existing selection handles stay valid.
func (s *SmartActive) networkChanged(now time.Time, through uint64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.startedAt = now
	s.previousNetworkThrough = through
	s.bootstrap = true
	s.selectionGeneration = 0
	s.lastFullGeneration = 0
	s.lastFullHistory = nil
	s.latestHistory = nil
	s.evidence = make(map[string]*smartEvidence)
	s.avoidUntil = make(map[string]time.Time)
	s.lastSwitchAt = time.Time{}
	s.recovered = nil
	s.activeProbe = smartActiveProbeEvidence{}
	s.rememberDecisionDiagnostics(nil, 0, "network_change")
	s.decision = smartDecision{action: pendingAction(s.active), reason: "network_change_waiting_for_verified_batch",
		from: candidateTag(s.active), state: "SUSPECT", mode: "network_change"}
}
