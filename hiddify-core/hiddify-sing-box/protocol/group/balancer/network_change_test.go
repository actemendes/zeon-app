package balancer

import (
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
)

func TestSmartActiveComparesEachStartupBatchThenRestoresHold(t *testing.T) {
	tags := []string{"one", "two", "three", "four"}
	s := newSmartActiveWithTags(tags...)
	h := make(map[string]*adapter.URLTestHistory)
	for _, tag := range tags {
		h[tag] = currentGenerationCheckingHistory(9)
	}
	for i, delay := range []uint16{640, 390, 235, 115} {
		h[tags[i]] = currentGenerationHealthyHistory(9, delay)
		s.UpdateOutboundsInfoForCompletedBatch(h, 9)
		if s.Now() != tags[i] || s.bootstrap != (i < len(tags)-1) {
			t.Fatalf("batch %d selected %q, bootstrap=%v, decision=%+v", i, s.Now(), s.bootstrap, s.decision)
		}
	}
	h["one"] = currentGenerationHealthyHistory(10, 19)
	for i, tag := range tags[1:] {
		h[tag] = currentGenerationHealthyHistory(10, []uint16{390, 235, 115}[i])
	}
	if s.UpdateOutboundsInfoForCompletedBatch(h, 10) || s.Now() != "four" {
		t.Fatalf("planned upgrade bypassed cooldown: %+v", s.decision)
	}
}

func TestSmartActiveHandoffRejectsPriorRankingAndProbe(t *testing.T) {
	s := newSmartActiveForTest()
	h := map[string]*adapter.URLTestHistory{
		"active":    currentGenerationHealthyHistory(6, 41),
		"candidate": currentGenerationHealthyHistory(6, 57),
	}
	s.UpdateOutboundsInfoForCompletedBatch(h, 6)
	s.lastSwitchAt = time.Now()
	s.avoidUntil["candidate"] = time.Now().Add(time.Minute)
	s.networkChanged(time.Now(), 7)
	// Old workers may return even after the new network is already available.
	h["active"] = currentGenerationFailedHistory(6, urltest.ErrorTypeTimeout)
	h["candidate"] = currentGenerationHealthyHistory(6, 17)
	if s.UpdateOutboundsInfoForCompletedBatch(h, 6) || s.Now() != "active" || s.lastFullHistory != nil {
		t.Fatal("old batch reused after network change")
	}
	if u := s.UpdateActiveProbe("active", h["active"], h); u != (smartActiveProbeUpdate{}) || s.activeProbe.tag != "" {
		t.Fatal("a stale probe counted as evidence against the new network")
	}
	h["active"] = currentGenerationFailedHistory(8, urltest.ErrorTypeTimeout)
	h["candidate"] = currentGenerationHealthyHistory(8, 89)
	if !s.UpdateOutboundsInfoForCompletedBatch(h, 8) || s.Now() != "candidate" || s.bootstrap {
		t.Fatalf("failed to recover with fresh measurements: %+v", s.decision)
	}
}

func TestCellularScheduleKeepsTenSecondChecksAfterStartup(t *testing.T) {
	now := time.Now()
	schedule := smartActiveProbeSchedule{cellular: true}
	schedule.observe("active", now)
	for i := 0; i < 32; i++ {
		if d := schedule.deadline().Sub(now); d != time.Duration(i)*10*time.Second {
			t.Fatalf("cellular probe %d at %v", i, d)
		}
		schedule.complete()
	}
	schedule.observe("replacement", now.Add(6*time.Minute))
	if !schedule.deadline().Equal(now.Add(6 * time.Minute)) {
		t.Fatal("a replacement needs an immediate check")
	}
}
