package urltest

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"net/http"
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

func probeZeonTarget(ctx context.Context, detour N.Dialer, api bool) (uint16, error) {
	target := ZeonInternetURL
	if api {
		target = ZeonHealthURL
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return 0, err
	}
	transport := &http.Transport{
		DisableKeepAlives: true,
		DialContext: func(_ context.Context, _, addr string) (net.Conn, error) {
			// net/http can detach the dial context. Always enforce the caller's
			// budget and never fall back to a direct socket or system proxy.
			return detour.DialContext(ctx, "tcp", M.ParseSocksaddr(addr))
		},
		TLSClientConfig: &tls.Config{Time: ntp.TimeFuncFromContext(ctx), RootCAs: adapter.RootPoolFromContext(ctx)},
	}
	defer transport.CloseIdleConnections()
	start := time.Now()
	resp, err := transport.RoundTrip(req)
	if err != nil {
		return 0, err
	}
	resp.Body.Close()
	if resp.TLS == nil || len(resp.TLS.VerifiedChains) == 0 {
		return 0, errors.New("unverified TLS")
	}
	if (api && (resp.StatusCode < 200 || resp.StatusCode >= 300)) || (!api && resp.StatusCode != http.StatusNoContent) {
		return 0, fmt.Errorf("bad status: %s", resp.Status)
	}
	return uint16(max(1, time.Since(start).Milliseconds())), nil
}
