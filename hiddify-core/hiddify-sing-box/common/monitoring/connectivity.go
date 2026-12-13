package monitoring

import (
	"context"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/hiddify/ipinfo"
)

func IsInternetOnly(h *adapter.URLTestHistory) bool {
	return h != nil && h.Success && !h.IsFromCache &&
		h.InternetDelay > 0 && h.InternetDelay < TimeoutDelay && h.InternetDelay == h.Delay &&
		(h.URLTestStatus == "" || h.URLTestStatus == urltest.StatusSuccess) &&
		(h.ErrorType == "" || h.ErrorType == urltest.ErrorTypeNone)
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

// The per-outbound check handles fallback. Never rotate the entire
// catalog to a timing-only URL after an outage.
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
	delay, internetOnly, err := urltest.MeasureZeon(ctx, outbound, m.delayURL)
	if err != nil {
		return adapter.URLTestHistory{}, err
	}
	sample := adapter.URLTestHistory{Delay: delay}
	if internetOnly {
		sample.InternetDelay = delay
	}
	return sample, nil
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
