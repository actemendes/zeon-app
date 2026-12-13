package urltest

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"sync"
	"sync/atomic"
	"time"

	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/common/ntp"
)

const (
	ZeonHealthURL   = "https://api.zeon-vps.online/health"
	ZeonInternetURL = "https://cp.cloudflare.com/generate_204"
)

// CheckZeonTargets uses a shared deadline and two independent connections to
// the same outbound. An unavailable control plane must not hide a working
// internet path. Conversely, generic connectivity is not proof of API access.
func CheckZeonTargets(ctx context.Context, detour N.Dialer) (apiMS, internetMS uint16, apiErr, internetErr error) {
	if detour == nil {
		err := errors.New("urltest dialer is nil")
		return 0, 0, err, err
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	type sample struct {
		api bool
		ms  uint16
		err error
	}
	results := make(chan sample, 2)
	probe := func(api bool) {
		ms, err := probeZeonTarget(ctx, detour, api)
		results <- sample{api, ms, err}
	}
	go probe(true)
	go probe(false)
	var apiDone, internetDone bool
	for !apiDone || !internetDone {
		select {
		case r := <-results:
			if r.api {
				apiMS, apiErr, apiDone = r.ms, r.err, true
			} else {
				internetMS, internetErr, internetDone = r.ms, r.err, true
			}
		case <-ctx.Done():
			if !apiDone {
				apiErr = ctx.Err()
			}
			if !internetDone {
				internetErr = ctx.Err()
			}
			return
		}
	}
	return
}

// Each probe owns a transport and can open exactly one connection. In
// particular net/http cannot silently redial when a server closes keep-alive.
type delayProbe struct {
	target    string
	transport *http.Transport
}

func newDelayProbe(ctx context.Context, detour N.Dialer, target string) *delayProbe {
	var dialed atomic.Bool
	return &delayProbe{target: target, transport: &http.Transport{
		DialContext: func(_ context.Context, _, addr string) (net.Conn, error) {
			if !dialed.CompareAndSwap(false, true) {
				return nil, errors.New("connection is no longer reusable")
			}
			// net/http may detach the dial context. Keep the original deadline.
			return detour.DialContext(ctx, "tcp", M.ParseSocksaddr(addr))
		},
		TLSClientConfig: &tls.Config{Time: ntp.TimeFuncFromContext(ctx), RootCAs: adapter.RootPoolFromContext(ctx)},
	}}
}

func (p *delayProbe) request(ctx context.Context, reuse bool) (uint16, error) {
	method := http.MethodHead
	if p.target == ZeonHealthURL || p.target == ZeonInternetURL {
		method = http.MethodGet
	}
	req, err := http.NewRequestWithContext(ctx, method, p.target, nil)
	if err != nil || req.URL.User != nil || req.URL.Hostname() == "" || (req.URL.Scheme != "https" && req.URL.Scheme != "http") {
		return 0, errors.New("invalid connection test URL")
	}
	start := time.Now()
	resp, err := p.transport.RoundTrip(req)
	if err != nil {
		return 0, err
	}
	elapsed := uint16(max(1, time.Since(start).Milliseconds()))
	defer resp.Body.Close()
	if req.URL.Scheme == "https" && (resp.TLS == nil || len(resp.TLS.VerifiedChains) == 0) {
		return 0, errors.New("unverified TLS")
	}
	// The user URL is timing-only. Like the original HEAD probe, allow
	// redirects as a response but never follow them or use them as proof.
	valid := resp.StatusCode >= 200 && resp.StatusCode < 400
	switch p.target {
	case ZeonHealthURL:
		valid = resp.StatusCode >= 200 && resp.StatusCode < 300
	case ZeonInternetURL:
		valid = resp.StatusCode == http.StatusNoContent
	}
	if !valid {
		return 0, fmt.Errorf("bad status: %s", resp.Status)
	}
	if reuse && !resp.Close && method == http.MethodGet {
		// Read only small health responses so HTTP/1.1 can reuse the socket.
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4097))
	}
	return elapsed, nil
}

func probeZeonTarget(ctx context.Context, detour N.Dialer, api bool) (uint16, error) {
	target := ZeonInternetURL
	if api {
		target = ZeonHealthURL
	}
	p := newDelayProbe(ctx, detour, target)
	defer p.transport.CloseIdleConnections()
	return p.request(ctx, false)
}

// Publish verified evidence before trying to improve its timing. A stalled
// repeat can then never turn a valid Cloudflare 204 into a failed check.
type pendingDelay struct {
	done chan struct{}
	ms   atomic.Uint32
}

func asyncDelay(ctx context.Context, detour N.Dialer, target string) *pendingDelay {
	result := &pendingDelay{done: make(chan struct{})}
	go func() {
		defer close(result.done)
		p := newDelayProbe(ctx, detour, target)
		defer p.transport.CloseIdleConnections()
		unified := IsUnifiedDelayFromContext(ctx)
		ms, err := p.request(ctx, unified)
		if err != nil {
			return
		}
		if !unified || target == ZeonInternetURL {
			result.ms.Store(uint32(ms))
		}
		if unified {
			if repeat, err := p.request(ctx, false); err == nil {
				result.ms.Store(uint32(repeat))
			}
		}
	}()
	return result
}

func (p *pendingDelay) wait(ctx context.Context) uint16 {
	select {
	case <-p.done:
	case <-ctx.Done():
	}
	return uint16(p.ms.Load())
}

// MeasureZeon separates evidence of reachability from the URL used for
// latency. Only a verified ZEON or Cloudflare response can admit a server.
func MeasureZeon(parent context.Context, detour N.Dialer, delayURL string) (delay uint16, internetOnly bool, err error) {
	if detour == nil {
		return 0, false, errors.New("urltest dialer is nil")
	}
	ctx, cancel := context.WithTimeout(parent, 5*time.Second)
	defer cancel()
	deadline, _ := ctx.Deadline()
	budget := time.Until(deadline)
	unified := IsUnifiedDelayFromContext(ctx)

	// A user site can be down even on a working network. Leave time to
	// reuse the health connection if its independent timing sample fails.
	var custom *pendingDelay
	if delayURL != "" && delayURL != ZeonHealthURL && delayURL != ZeonInternetURL {
		timing, stop := context.WithTimeout(ctx, budget*2/3)
		defer stop()
		custom = asyncDelay(timing, detour, delayURL)
	}

	// Start Cloudflare on API failure, or early enough to cover a stalled
	// API within the same budget. Never dial the same target twice.
	cloud := sync.OnceValue(func() *pendingDelay {
		return asyncDelay(ctx, detour, ZeonInternetURL)
	})
	if delayURL == ZeonInternetURL {
		cloud()
	}
	timer := time.AfterFunc(min(900*time.Millisecond, budget/3), func() { cloud() })
	api := newDelayProbe(ctx, detour, ZeonHealthURL)
	defer api.transport.CloseIdleConnections()
	first, apiErr := api.request(ctx, unified)
	timer.Stop()

	var internet uint16
	if apiErr != nil || delayURL == ZeonInternetURL {
		internet = cloud().wait(ctx)
		if apiErr != nil && internet == 0 {
			return 0, false, apiErr
		}
	}
	if custom != nil {
		if ms := custom.wait(ctx); ms > 0 {
			return ms, apiErr != nil, nil
		}
	}
	if internet > 0 {
		return internet, apiErr != nil, nil
	}
	if unified && ctx.Err() == nil {
		if ms, e := api.request(ctx, false); e == nil {
			return ms, false, nil
		}
	}
	// A closed socket or failed repeat does not undo a verified response.
	return first, false, nil
}
