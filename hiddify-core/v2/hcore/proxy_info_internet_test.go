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
		Time: time.Now(), Delay: monitoring.TimeoutDelay, InternetDelay: 123,
		URLTestStatus: urltest.StatusFailed, ErrorType: urltest.ErrorTypeTimeout,
		CheckGeneration: 2, CombinedReady: true,
	}
	got := h.GetProxyInfo(&history, proxyInfoLeaf{})
	if got.UrlTestStatus != "internet_only" || got.UrlTestDelay != 123 || got.Success || got.ErrorType != urltest.ErrorTypeTimeout {
		t.Fatalf("wrong leaf status: %v", got)
	}
	if history.Delay != monitoring.TimeoutDelay || history.Success || history.URLTestStatus != urltest.StatusFailed {
		t.Fatalf("presentation mutated ranking: %+v", history)
	}
	if group := h.GetProxyInfo(&history, proxyInfoGroup{}); group.UrlTestStatus != urltest.StatusFailed || group.UrlTestDelay == 123 {
		t.Fatalf("leaf delay propagated to group: %v", group)
	}
	history.IsFromCache = true
	if cached := h.GetProxyInfo(&history, proxyInfoLeaf{}); cached.UrlTestStatus == "internet_only" || cached.UrlTestDelay != 0 {
		t.Fatalf("cached result presented as current: %v", cached)
	}
	history.IsFromCache, history.CombinedReady = false, false
	if pending := h.GetProxyInfo(&history, proxyInfoLeaf{}); pending.UrlTestStatus != urltest.StatusChecking || pending.UrlTestDelay != 0 {
		t.Fatalf("pending result presented as current: %v", pending)
	}
}
