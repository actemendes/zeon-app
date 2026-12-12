package libbox

import (
	"context"
	stdjson "encoding/json"
	"net"
	"net/http"
	"strings"
	"sync/atomic"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/json"
	"github.com/sagernet/sing/common/logger"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/sing/service"
)

// A temporary outbound needs DNS and the normal protocol implementations,
// but must never open a TUN, register platform listeners or join the VPN.
type probePlatform struct{ platformInterfaceStub }
type probeMonitor struct{ interfaceMonitorStub }

func (*probePlatform) UsePlatformAutoDetectInterfaceControl() bool { return false }
func (*probePlatform) CreateDefaultInterfaceMonitor(logger.Logger) tun.DefaultInterfaceMonitor {
	return &probeMonitor{}
}
func (*probeMonitor) Start() error { return nil }
func (*probeMonitor) Close() error { return nil }

var personalProbeBusy atomic.Bool

// The argument is the core's normalized single outbound. Do not accept a
// complete config, external files (including download TLS), plugins or routes.
func validProbeFields(value any, depth int) bool {
	if depth > 24 {
		return false
	}
	switch v := value.(type) {
	case map[string]any:
		for k, child := range v {
			key := strings.ToLower(k)
			switch key {
			case "detour", "plugin", "plugin_opts", "netns", "bind_interface", "routing_mark", "domain_resolver", "outbounds", "inbounds", "route":
				return false
			}
			if strings.HasSuffix(key, "_path") || !validProbeFields(child, depth+1) {
				return false
			}
		}
	case []any:
		for _, child := range v {
			if !validProbeFields(child, depth+1) {
				return false
			}
		}
	}
	return true
}

// ProbePersonalServer returns elapsed milliseconds, -1 on a transport failure,
// -2 when busy, -3 on invalid input. Never expose the config or dial errors.
func ProbePersonalServer(config string) int64 {
	return probeIsolated(config, 10*time.Second, probePersonalHTTPS)
}

// ProbeZeonTargets shares one isolated outbound between the two catalog
// checks. Use a string for gomobile. Neither keys nor errors cross the bridge.
func ProbeZeonTargets(config string) string {
	timing := struct {
		API        int64 `json:"apiMs"`
		Cloudflare int64 `json:"cloudflareMs"`
	}{-1, -1}
	status := probeIsolated(config, 5*time.Second, func(ctx context.Context, leaf adapter.Outbound) int64 {
		api, internet, apiErr, internetErr := urltest.CheckZeonTargets(ctx, leaf)
		if apiErr == nil && api > 0 {
			timing.API = int64(api)
		}
		if internetErr == nil && internet > 0 {
			timing.Cloudflare = int64(internet)
		}
		return 0
	})
	if status < 0 {
		timing.API, timing.Cloudflare = status, status
	}
	result, _ := stdjson.Marshal(timing)
	return string(result)
}

func probeIsolated(config string, timeout time.Duration, probe func(context.Context, adapter.Outbound) int64) (result int64) {
	if !personalProbeBusy.CompareAndSwap(false, true) {
		return -2
	}
	defer personalProbeBusy.Store(false)
	defer func() {
		if recover() != nil {
			result = -3
		}
	}()
	if len(config) == 0 || len(config) > 256*1024 {
		return -3
	}
	var fields map[string]any
	if stdjson.Unmarshal([]byte(config), &fields) != nil || !validProbeFields(fields, 0) {
		return -3
	}
	ctx, cancel := context.WithTimeout(baseContext(nil), timeout)
	defer cancel()
	ctx = service.ContextWith[adapter.PlatformInterface](ctx, &probePlatform{})
	var node option.Outbound
	if json.UnmarshalContext(ctx, []byte(config), &node) != nil {
		return -3
	}
	switch node.Type {
	case "vless", "vmess", "trojan", "shadowsocks", "hysteria2", "hysteria":
	default:
		return -3
	}
	server, ok := node.Options.(option.ServerOptionsWrapper)
	if !ok || server.TakeServerOptions().Server == "" || server.TakeServerOptions().ServerPort == 0 {
		return -3
	}
	node.Tag = "personal-probe"
	instance, err := box.New(box.Options{Context: ctx, Options: option.Options{
		Log:       &option.LogOptions{Disabled: true},
		Outbounds: []option.Outbound{node},
	}})
	if err != nil {
		return -3
	}
	defer instance.Close()
	// PreStart initializes DNS and the outbound but leaves the background
	// monitoring workers and their automatic tests stopped.
	if instance.PreStart() != nil {
		return -3
	}
	leaf, found := instance.Outbound().Outbound(node.Tag)
	if !found || leaf.Type() != node.Type || len(leaf.Dependencies()) != 0 {
		return -3
	}
	return probe(ctx, leaf)
}

func probePersonalHTTPS(ctx context.Context, leaf adapter.Outbound) int64 {
	const target = "cp.cloudflare.com:443"
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://cp.cloudflare.com/generate_204", nil)
	if err != nil {
		return -3
	}
	transport := &http.Transport{
		DisableKeepAlives: true,
		DialContext: func(context.Context, string, string) (net.Conn, error) {
			// net/http detaches the dial context. Keep our original deadline
			// and use only this exact proxy, even on errors.
			return leaf.DialContext(ctx, "tcp", M.ParseSocksaddr(target))
		},
	}
	defer transport.CloseIdleConnections()
	start := time.Now()
	response, err := transport.RoundTrip(request)
	if err != nil {
		return -1
	}
	response.Body.Close()
	if response.StatusCode != http.StatusNoContent || response.TLS == nil || len(response.TLS.VerifiedChains) == 0 {
		return -1
	}
	return max(1, time.Since(start).Milliseconds())
}
