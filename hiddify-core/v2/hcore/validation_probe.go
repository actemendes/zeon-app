//go:build android && zeon_route_validation

package hcore

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptrace"
	"strings"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/hcommon"
	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/ws"
)

// Use the running Android core's actual leaf, with no monitor cache, group
// fallback or direct dial. The destination cannot be supplied by the caller.
func androidValidationProbe(ctx context.Context, tag string) *hcommon.Response {
	leaf, matched := strings.CutPrefix(tag, "zeon-android-validation-204:")
	if !matched {
		return nil
	}
	start := time.Now()
	stage := "unavailable"
	var phase atomic.Value
	phase.Store("setup")
	result := func(status int) *hcommon.Response {
		return &hcommon.Response{Code: hcommon.ResponseCode_OK, Message: fmt.Sprintf(
			`{"status":%d,"elapsed_ms":%d,"stage":"%s","phase":"%s"}`, status, time.Since(start).Milliseconds(), stage, phase.Load())}
	}
	box := static.Box()
	if box == nil || leaf == "" {
		return result(0)
	}
	outbound, found := box.Outbound().Outbound(leaf)
	if !found || outbound.Type() == "direct" || outbound.Type() == "block" {
		return result(0)
	}
	if _, group := outbound.(adapter.OutboundGroup); group {
		return result(0)
	}
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	// Some transports return a lazy stream. "target_tls" means that the
	// HTTP client attempted its handshake, not that the proxy accepted it.
	ctx = httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
		TLSHandshakeStart: func() { phase.Store("target_tls") },
		TLSHandshakeDone: func(_ tls.ConnectionState, err error) {
			if err == nil {
				phase.Store("request")
			}
		},
		WroteRequest: func(info httptrace.WroteRequestInfo) {
			if info.Err == nil {
				phase.Store("response")
			}
		},
		GotFirstResponseByte: func() { phase.Store("headers") },
	})
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://cp.cloudflare.com/generate_204", nil)
	if err != nil {
		return result(0)
	}
	transport := &http.Transport{
		DisableKeepAlives: true,
		DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
			phase.Store("outbound")
			return outbound.DialContext(ctx, "tcp", M.ParseSocksaddr(addr))
		},
	}
	defer transport.CloseIdleConnections()
	response, err := transport.RoundTrip(request)
	if err != nil {
		stage = "connection"
		// Record a category only. Dial errors can contain private addresses.
		message := strings.ToLower(err.Error())
		for _, kind := range []string{"timeout", "deadline", "refused", "reality", "certificate", "reset", "eof", "tls", "unreachable"} {
			if strings.Contains(message, kind) {
				stage = kind
				break
			}
		}
		var upgrade ws.StatusError
		if errors.As(err, &upgrade) && upgrade >= 100 && upgrade <= 599 {
			phase.Store("ws_upgrade")
			stage = fmt.Sprintf("ws_%d", upgrade)
		}
		return result(0)
	}
	response.Body.Close()
	phase.Store("complete")
	stage = "http"
	return result(response.StatusCode)
}
