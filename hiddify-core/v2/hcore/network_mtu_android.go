package hcore

import (
	"errors"
	"os"
	"strings"

	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/adapter"
)

// AndroidNetworkRestart is kept by the service for one replacement only.
// Capture the actual session before closing the TUN. A stale saved profile
// or a previous selector preference must not change the user's selection.
type AndroidNetworkRestart struct {
	request   *StartRequest
	selected  string
	transport string
	mtu       int
}

func dynamicTun(options *config.HiddifyOptions) bool {
	if options == nil || !options.EnableTun {
		return false
	}
	mode := strings.TrimSpace(options.NetworkMtuMode)
	return mode == "" || strings.EqualFold(mode, "dynamic")
}

func PrepareAndroidNetworkRestart(transport string, mtu int) *AndroidNetworkRestart {
	if mtu < 1280 || mtu > 9000 || !static.lock.TryLock() {
		return nil
	}
	defer static.lock.Unlock()
	req := static.previousStartRequest
	if static.CoreState != CoreStates_STARTED || !dynamicTun(static.HiddifyOptions) ||
		req == nil || req.EnableRawConfig || (req.ConfigContent == "" && req.ConfigPath == "") {
		return nil
	}
	// A refresh may have removed a path-only profile. Preserve the working
	// tunnel until there is a usable source for its replacement.
	if req.ConfigContent == "" {
		info, err := os.Stat(req.ConfigPath)
		if err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
			return nil
		}
	}
	box := static.Box()
	if box == nil {
		return nil
	}
	plan := &AndroidNetworkRestart{request: req, transport: transport, mtu: mtu}
	if out, ok := box.Outbound().Outbound(config.OutboundSelectTag); ok {
		if selector, ok := out.(adapter.OutboundGroup); ok {
			plan.selected = selector.Now()
		}
	}
	return plan
}

// Start is called inside Android's exclusive native startup, after Setup has
// restored the saved options. Apply only session-local overrides, so the MTU
// and selector are consistent with the new TUN without changing preferences.
func (p *AndroidNetworkRestart) Start() error {
	static.lock.Lock()
	if static.CoreState != CoreStates_STOPPED || static.previousStartRequest != p.request ||
		!dynamicTun(static.HiddifyOptions) {
		static.lock.Unlock()
		return errors.New("network restart no longer owns a dynamic TUN")
	}
	opts := *static.HiddifyOptions
	opts.NetworkInterfaceMTU = p.mtu
	opts.NetworkTransportType = p.transport
	if p.selected != "" {
		opts.PreferredSelectorOutbound = p.selected
	}
	static.HiddifyOptions = &opts
	ctx := static.BaseContext
	static.lock.Unlock()
	resp, err := StartService(ctx, p.request)
	if err != nil {
		return err
	}
	if resp.GetCoreState() != CoreStates_STARTED || resp.GetMessageType() == MessageType_ALREADY_STARTED {
		return errors.New("network restart did not start a new core")
	}
	return nil
}
