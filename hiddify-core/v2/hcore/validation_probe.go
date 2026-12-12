//go:build android && zeon_route_validation

package hcore

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"strings"
	"time"

	"github.com/hiddify/hiddify-core/v2/hcommon"
	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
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
	result := func(status int) *hcommon.Response {
		return &hcommon.Response{Code: hcommon.ResponseCode_OK, Message: fmt.Sprintf(
			`{"status":%d,"elapsed_ms":%d,"stage":"%s"}`, status, time.Since(start).Milliseconds(), stage)}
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
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://cp.cloudflare.com/generate_204", nil)
	if err != nil {
		return result(0)
	}
	transport := &http.Transport{
		DisableKeepAlives: true,
		DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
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
		return result(0)
	}
	response.Body.Close()
	stage = "http"
	return result(response.StatusCode)
}
