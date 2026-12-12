package monitoring

import (
	"context"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/hiddify/ipinfo"
)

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

func (m *OutboundMonitoring) checkConnectivity(ctx context.Context, outbound adapter.Outbound) (adapter.URLTestHistory, error) {
	target := defaultURLTest
	if len(m.urls) > 0 {
		idx := m.currentLinkIndex.Load()
		if int(idx) >= len(m.urls) {
			idx = 0
		}
		target = m.urls[idx]
	}
	if target != urltest.ZeonHealthURL {
		delay, err := urltest.URLTest(ctx, target, outbound)
		return adapter.URLTestHistory{Delay: delay}, err
	}
	api, internet, err, internetErr := urltest.CheckZeonTargets(ctx, outbound)
	result := adapter.URLTestHistory{Delay: api}
	if err != nil && internetErr == nil && internet > 0 && internet < TimeoutDelay {
		result.InternetDelay = internet
	}
	return result, err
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
