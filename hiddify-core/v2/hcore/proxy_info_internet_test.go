package hcore

import (
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/monitoring"
	"github.com/sagernet/sing-box/common/urltest"
)

type proxyInfoLeaf struct{ adapter.Outbound }

func (proxyInfoLeaf) Tag() string         { return "test" }
func (proxyInfoLeaf) DisplayType() string { return "test" }

type proxyInfoGroup struct{ adapter.OutboundGroup }

func (proxyInfoGroup) Tag() string         { return "group" }
func (proxyInfoGroup) DisplayType() string { return "group" }
func (proxyInfoGroup) Now() string         { return "test" }

func TestProxyInfoInternetOnly(t *testing.T) {
	h := &HiddifyInstance{}
	history := adapter.URLTestHistory{
		Time: time.Now(), Delay: 123, InternetDelay: 123, Success: true,
		URLTestStatus: urltest.StatusSuccess, ErrorType: urltest.ErrorTypeNone, HealthScore: 75,
		CheckGeneration: 2, CombinedReady: true,
	}
	got := h.GetProxyInfo(&history, proxyInfoLeaf{})
	if got.UrlTestStatus != "internet_only" || got.UrlTestDelay != 123 || !got.Success ||
		got.ErrorType != urltest.ErrorTypeNone || got.HealthScore != 75 {
		t.Fatalf("wrong leaf status: %v", got)
	}
	if history.Delay != 123 || !history.Success || history.URLTestStatus != urltest.StatusSuccess {
		t.Fatalf("presentation mutated ranking: %+v", history)
	}
	if group := h.GetProxyInfo(&history, proxyInfoGroup{}); group.UrlTestStatus != urltest.StatusSuccess || !group.Success {
		t.Fatalf("leaf warning propagated to group: %v", group)
	}
	history.IsFromCache = true
	if cached := h.GetProxyInfo(&history, proxyInfoLeaf{}); cached.UrlTestStatus == "internet_only" || cached.UrlTestDelay != 0 {
		t.Fatalf("cached result presented as current: %v", cached)
	}
	history.IsFromCache, history.CombinedReady = false, false
	if pending := h.GetProxyInfo(&history, proxyInfoLeaf{}); pending.UrlTestStatus != urltest.StatusChecking || pending.UrlTestDelay != 0 {
		t.Fatalf("pending result presented as current: %v", pending)
	}
	history.CombinedReady, history.Success = true, false
	history.URLTestStatus, history.Delay = urltest.StatusFailed, monitoring.TimeoutDelay
	if failed := h.GetProxyInfo(&history, proxyInfoLeaf{}); failed.Success || failed.UrlTestStatus != urltest.StatusFailed {
		t.Fatalf("stale delay presented as current: %v", failed)
	}
}
