package monitoring

import (
	"context"
	"slices"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
)

func TestNetworkRefreshCoalescesAndPrioritizesActive(t *testing.T) {
	m := overlappingGenerationMonitor("active", 1, 1)
	if m.RequestNetworkRefresh("old") != 0 || m.networkRefresh.Load() != nil {
		t.Fatal("enqueued a refresh on a stopped monitor")
	}
	m.started.Store(true)
	m.cycleRunning.Store(true)
	first := m.RequestNetworkRefresh("old")
	second := m.RequestNetworkRefresh("active")
	latest := m.networkRefresh.Load()
	if first <= 1 || second <= first || latest == nil || *latest != "active" {
		t.Fatalf("unexpected link changes %d %d %v", first, second, latest)
	}
	tags := []string{"a", "b", "active", "c"}
	prioritizeActive(tags, *latest)
	prioritizeActive(tags, "not-in-pool")
	if !slices.Equal(tags, []string{"active", "a", "b", "c"}) {
		t.Fatalf("lost or reordered candidates: %v", tags)
	}
	m.mainInterval = time.Minute
	m.outbounds["active"].history.Time = time.Now()
	m.outbounds["active"].testing = true
	if len(m.collectCycleTargets(false)) != 0 || len(m.collectCycleTargets(true)) != 1 {
		t.Fatal("new link must recheck even a busy route")
	}
}

func TestNetworkHandoffStopsAfterInFlightBatch(t *testing.T) {
	m := overlappingGenerationMonitor("active", 1, 1)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	m.ctx = ctx
	m.outbounds["later"] = &outboundState{history: adapter.URLTestHistory{CheckGeneration: 1}}
	m.workersCount = 1
	m.started.Store(true)
	m.cycleRunning.Store(true)
	done := make(chan []testOutcome, 1)
	go func() { done <- m.runStage(1, []string{"active", "later"}) }()
	select {
	case task := <-m.normalQueue:
		m.RequestNetworkRefresh("active")
		task.resultCh <- testOutcome{outboundTag: task.outboundTag, cycleID: 1}
	case <-ctx.Done():
		t.Fatal("first batch was not enqueued")
	}
	select {
	case next := <-m.normalQueue:
		t.Fatalf("obsolete batch scheduled for %s", next.outboundTag)
	case results := <-done:
		if len(results) != 0 || m.networkRefresh.Load() == nil {
			t.Fatal("old batch was published or refresh was lost")
		}
	case <-ctx.Done():
		t.Fatal("network refresh stalled behind the old cycle")
	}
}

func TestNetworkHandoffClearsOldHealthButPreservesPolicy(t *testing.T) {
	m := overlappingGenerationMonitor("active", 1, 1)
	m.runtimeStats = map[string]*adapter.RuntimePenaltyStats{"active": {Penalty: 70, UpdatedAt: time.Now()}}
	m.runtimeTraffic = map[string]*adapter.RuntimeTrafficStats{"active": {}}
	state := m.outbounds["active"]
	state.history.RuntimePenalty = 70
	state.history.RealUserPenalty = 50
	state.history.DegradationPoints = 12
	state.history.IPv6Generation = 1
	state.history.PolicyPenalty = 9
	state.priorityQueued = true
	m.beginNetworkGeneration(3, []string{"active"})
	if m.runtimePenaltyForTag("active") != 0 || len(m.runtimeTraffic) != 0 || state.priorityQueued {
		t.Fatal("new network inherited runtime evidence or pending probes")
	}
	if h := state.history; h.CheckGeneration != 3 || h.PolicyPenalty != 9 || h.RuntimePenalty != 0 ||
		h.RealUserPenalty != 0 || h.DegradationPoints != 0 || h.IPv6Generation != 0 {
		t.Fatalf("wrong evidence on new link: %+v", h)
	}
	if result := m.applyResult(testOutcome{outboundTag: "active", cycleID: 1, fullGeneration: true}); result != nil {
		t.Fatal("old manual refresh overwrote the new network")
	}
}
