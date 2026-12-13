package mobile

import "github.com/hiddify/hiddify-core/v2/hcore"

// NetworkRestart is an opaque one-session handle. No profile contents or
// server credentials cross the Java bridge.
type NetworkRestart struct {
	plan *hcore.AndroidNetworkRestart
}

func PrepareNetworkRestart(transport string, mtu int32) *NetworkRestart {
	plan := hcore.PrepareAndroidNetworkRestart(transport, int(mtu))
	if plan == nil {
		return nil
	}
	return &NetworkRestart{plan: plan}
}

func (r *NetworkRestart) Start() error {
	return r.plan.Start()
}
