package monitoring

import (
	"context"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/hiddify/ipinfo"
)

// InternetOnlyPenalty affects selection, not network policy or failure streaks.
const InternetOnlyPenalty = 15

func IsInternetOnly(h *adapter.URLTestHistory) bool {
	return h != nil && h.Success && !h.IsFromCache &&
		h.InternetDelay > 0 && h.InternetDelay < TimeoutDelay && h.InternetDelay == h.Delay &&
		(h.URLTestStatus == "" || h.URLTestStatus == urltest.StatusSuccess) &&
		(h.ErrorType == "" || h.ErrorType == urltest.ErrorTypeNone)
}

// ApplyInternetOnlyPenalty takes a freshly calculated score, not a stored
// HealthScore. Monitoring and the balancer independently rescore live probes.
func ApplyInternetOnlyPenalty(h *adapter.URLTestHistory, score int) int {
	if IsInternetOnly(h) {
		return max(0, score-InternetOnlyPenalty)
	}
	return score
}

// The worker has its own hard stop for uncooperative dialers. Give the
// two-target probe time to return a partial result before that outer stop.
func probeBudget(parent context.Context, timeout time.Duration) (context.Context, context.CancelFunc) {
	if timeout <= 0 {
		timeout = defaultURLTestTimeout
	}
	if deadline, ok := parent.Deadline(); ok {
		timeout = min(timeout, time.Until(deadline))
	}
	return context.WithTimeout(parent, timeout-min(timeout/5, 150*time.Millisecond))
}

// ZEON checks both targets per outbound. A whole-catalog outage must not
// rotate the next probe to a generic URL and bypass that check.
func monitoringTargets(urls []string) []string {
	if len(urls) > 1 && urls[0] == urltest.ZeonHealthURL {
		return urls[:1]
	}
	return urls
}

func (m *OutboundMonitoring) checkConnectivity(ctx context.Context, outbound adapter.Outbound) (adapter.URLTestHistory, error) {
	target := defaultURLTest
	if targets := monitoringTargets(m.urls); len(targets) > 0 {
		idx := m.currentLinkIndex.Load()
		if idx >= uint32(len(targets)) {
			idx = 0
		}
		target = targets[idx]
	}
	if target != urltest.ZeonHealthURL {
		delay, err := urltest.URLTest(ctx, target, outbound)
		return adapter.URLTestHistory{Delay: delay}, err
	}
	api, internet, err, internetErr := urltest.CheckZeonTargets(ctx, outbound)
	if err != nil && internetErr == nil && internet > 0 && internet < TimeoutDelay {
		// Verified access through this outbound is valid transport evidence.
		// Feeding the API error into the failure path would trigger failover.
		return adapter.URLTestHistory{Delay: internet, InternetDelay: internet}, nil
	}
	return adapter.URLTestHistory{Delay: api}, err
}

// A metadata provider may ignore cancellation. Bound the wait separately
// so it cannot discard a successful HTTP sample or hold up the next batch.
func (m *OutboundMonitoring) lookupIPInfo(parent context.Context, outbound adapter.Outbound) *ipinfo.IpInfo {
	if parent.Err() != nil {
		return nil
	}
	ctx, cancel := context.WithTimeout(parent, 1500*time.Millisecond)
	defer cancel()
	done := make(chan *ipinfo.IpInfo, 1)
	go func() {
		info, _, err := ipinfo.GetIpInfo(m.logger, ctx, outbound)
		if err != nil {
			info = nil
		}
		done <- info
	}()
	select {
	case info := <-done:
		return info
	case <-ctx.Done():
		return nil
	}
}
