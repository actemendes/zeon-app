package monitoring

import (
	"context"
	"errors"
	"net"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"
)

func TestZeonMonitoringTargets(t *testing.T) {
	m, err := NewOutboundMonitoring(context.Background(), log.NewNOPFactory().NewLogger("test"),
		option.MonitoringOptions{URLs: []string{urltest.ZeonHealthURL, defaultURLTest}})
	if err != nil {
		t.Fatal(err)
	}
	defer m.cancel()
	if len(m.urls) != 1 || m.urls[0] != urltest.ZeonHealthURL {
		t.Fatalf("global fallback could override the API: %v", m.urls)
	}
	out := newActiveProbeTestOutbound("active")
	out.fail = true
	m.outbounds["active"] = &outboundState{outbound: out}
	result, err := m.ProbeActiveOutbound(m.ctx, "active")
	if err == nil || result.History.Success || result.History.InternetDelay != 0 || out.dials.Load() != 2 {
		t.Fatalf("active probe: history=%+v dials=%d err=%v", result.History, out.dials.Load(), err)
	}
	history, err := m.tester(m.ctx, "active")
	if err == nil || history.Success || history.InternetDelay != 0 || out.dials.Load() != 4 {
		t.Fatalf("full probe: history=%+v dials=%d err=%v", history, out.dials.Load(), err)
	}
}

func TestInternetDelayDoesNotPromoteOrOutliveFailedCheck(t *testing.T) {
	m := newActiveProbePresentationTestMonitor(t, adapter.URLTestHistory{})
	failure := m.newTaskErrorOutcome("active", 1, false, true, context.DeadlineExceeded)
	failure.history.InternetDelay = 78
	m.applyResult(failure)
	if h := m.OutboundsHistory("")["active"]; h.InternetDelay != 78 || h.Success || h.URLTestStatus != urltest.StatusFailed {
		t.Fatalf("lost partial result: %+v", h)
	}
	if h := m.OutboundsRankingHistory("")["active"]; h.Success || h.Delay != TimeoutDelay || h.URLTestStatus != urltest.StatusFailed {
		t.Fatalf("promoted internet-only probe to API success: %+v", h)
	}
	m.applyResult(m.newTaskErrorOutcome("active", 1, false, true, context.DeadlineExceeded))
	if h := m.OutboundsHistory("")["active"]; h.InternetDelay != 0 {
		t.Fatalf("stale result after both targets failed: %+v", h)
	}
	m.applyResult(failure)
	m.beginCheckGeneration(2, []string{"active"}, "test")
	if h := m.OutboundsHistory("")["active"]; h.InternetDelay != 0 || h.URLTestStatus != urltest.StatusChecking {
		t.Fatalf("stale result after generation reset: %+v", h)
	}
}

type stalledMetadataOutbound struct {
	*activeProbeTestOutbound
	release   <-chan struct{}
	attempted atomic.Bool
}

func (o *stalledMetadataOutbound) DialContext(ctx context.Context, network string, dst M.Socksaddr) (net.Conn, error) {
	if dst.Fqdn == "probe.invalid" {
		return o.activeProbeTestOutbound.DialContext(ctx, network, dst)
	}
	o.attempted.Store(true)
	<-o.release
	return nil, errors.New("released")
}

func TestMetadataTimeoutKeepsSuccessfulPing(t *testing.T) {
	m := newActiveProbePresentationTestMonitor(t, adapter.URLTestHistory{})
	release := make(chan struct{})
	defer close(release)
	out := &stalledMetadataOutbound{activeProbeTestOutbound: newActiveProbeTestOutbound("active"), release: release}
	m.outbounds["active"].outbound = out
	m.urls = []string{"http://probe.invalid/health"}
	h, err, hardStop := runURLTestWithHardTimeout(m.ctx, 500*time.Millisecond, func(ctx context.Context) (adapter.URLTestHistory, error) {
		return m.tester(ctx, "active")
	})
	if !out.attempted.Load() || err != nil || hardStop || !h.Success || h.Delay == 0 || h.Delay >= TimeoutDelay || h.IpInfo != nil {
		t.Fatalf("metadata wait lost ping: history=%+v err=%v hardStop=%t", h, err, hardStop)
	}
}
