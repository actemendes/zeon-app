package monitoring

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/log"
	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"
	"github.com/sagernet/sing/service"
)

func TestZeonMonitoringTargets(t *testing.T) {
	m, err := NewOutboundMonitoring(context.Background(), log.NewNOPFactory().NewLogger("test"),
		option.MonitoringOptions{URLs: []string{urltest.ZeonHealthURL, defaultURLTest}})
	if err != nil {
		t.Fatal(err)
	}
	defer m.cancel()
	if len(m.urls) != 1 || m.urls[0] != urltest.ZeonHealthURL {
		t.Fatalf("global fallback could override the API: %v", m.urls)
	}
	out := newActiveProbeTestOutbound("active")
	out.fail = true
	m.outbounds["active"] = &outboundState{outbound: out}
	result, err := m.ProbeActiveOutbound(m.ctx, "active")
	if err == nil || result.History.Success || result.History.InternetDelay != 0 || out.dials.Load() != 2 {
		t.Fatalf("active probe: history=%+v dials=%d err=%v", result.History, out.dials.Load(), err)
	}
	history, err := m.tester(m.ctx, "active")
	if err == nil || history.Success || history.InternetDelay != 0 || out.dials.Load() != 4 {
		t.Fatalf("full probe: history=%+v dials=%d err=%v", history, out.dials.Load(), err)
	}
}

func TestMonitoringOutageKeepsDualProbeAndCustomFallback(t *testing.T) {
	for _, tc := range []struct {
		name            string
		first           string
		wantGenerations uint64
		wantIndex       uint32
	}{
		{"dual", urltest.ZeonHealthURL, 1, 0},
		{"custom", "http://probe.invalid/health", 2, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			m, err := NewOutboundMonitoring(context.Background(), log.NewNOPFactory().NewLogger("test"), option.MonitoringOptions{})
			if err != nil {
				t.Fatal(err)
			}
			// Exercise the cycle itself with an untrimmed target list.
			m.urls = []string{tc.first, defaultURLTest}
			out := newActiveProbeTestOutbound("active")
			out.fail = true
			m.outbounds["active"] = &outboundState{outbound: out}
			m.workerWG.Add(1)
			go m.workerLoop()
			defer func() {
				m.cancel()
				m.workerWG.Wait()
			}()
			m.runCycle()
			if m.cycleSeq != tc.wantGenerations || m.currentLinkIndex.Load() != tc.wantIndex || out.dials.Load() != 2 {
				t.Fatalf("unexpected retry: generations=%d index=%d dials=%d", m.cycleSeq, m.currentLinkIndex.Load(), out.dials.Load())
			}
			if tc.first == urltest.ZeonHealthURL {
				m.currentLinkIndex.Store(1)
				if _, err := m.checkConnectivity(m.ctx, out); err == nil || out.dials.Load() != 4 {
					t.Fatalf("stale index bypassed dual probe: dials=%d error=%v", out.dials.Load(), err)
				}
			}
		})
	}
}

type localInternetRoots struct {
	adapter.CertificateStore
	roots *x509.CertPool
}

func (s localInternetRoots) Pool() *x509.CertPool { return s.roots }

type localInternetOutbound struct {
	*activeProbeTestOutbound
	addr string
}

func (o *localInternetOutbound) DialContext(ctx context.Context, network string, dst M.Socksaddr) (net.Conn, error) {
	if dst.String() != "cp.cloudflare.com:443" && dst.String() != "api.zeon-vps.online:443" {
		return nil, errors.New("no metadata")
	}
	return (&net.Dialer{}).DialContext(ctx, network, o.addr)
}

func TestInternetOnlyFullAndActiveChecks(t *testing.T) {
	pub, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	cert := &x509.Certificate{
		SerialNumber: big.NewInt(1), DNSNames: []string{"api.zeon-vps.online", "cp.cloudflare.com"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
	}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, pub, key)
	if err != nil {
		t.Fatal(err)
	}
	leaf, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(leaf)
	var apiStatus, internetStatus, heads atomic.Int32
	apiStatus.Store(http.StatusServiceUnavailable)
	internetStatus.Store(http.StatusNoContent)
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		switch req.Host + req.URL.Path {
		case "api.zeon-vps.online/latency":
			if req.Method == http.MethodHead {
				heads.Add(1)
			}
			w.WriteHeader(http.StatusNoContent)
		case "api.zeon-vps.online/health":
			w.WriteHeader(int(apiStatus.Load()))
		case "cp.cloudflare.com/generate_204":
			w.WriteHeader(int(internetStatus.Load()))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	server.TLS = &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}}
	server.StartTLS()
	defer server.Close()

	m := newActiveProbePresentationTestMonitor(t, adapter.URLTestHistory{})
	m.ctx = service.ContextWith[adapter.CertificateStore](m.ctx, localInternetRoots{roots: pool})
	m.ctx = urltest.ContextWithIsUnifiedDelay(m.ctx)
	m.delayURL = "https://api.zeon-vps.online/latency"
	m.urls = []string{urltest.ZeonHealthURL}
	m.outbounds["active"].outbound = &localInternetOutbound{newActiveProbeTestOutbound("active"), server.Listener.Addr().String()}
	assertYellow := func(h *adapter.URLTestHistory) {
		t.Helper()
		if !IsInternetOnly(h) || !h.CombinedReady || h.URLTestStatus != urltest.StatusSuccess ||
			h.ErrorType != urltest.ErrorTypeNone || h.DegradationPoints != 0 {
			t.Fatalf("verified Cloudflare response not usable: %+v", h)
		}
		green := *h
		green.InternetDelay = 0
		refreshHealthScore("active", &green, false)
		if h.HealthScore != green.HealthScore || h.PolicyPenalty != 0 {
			t.Fatalf("unexpected penalty: partial=%+v regular=%+v", h, green)
		}
	}
	m.beginCheckGeneration(1, []string{"active"}, "test")
	if outcome := m.executeManualRefreshTarget(m.ctx, 1, "active"); outcome.err != nil {
		t.Fatal(outcome.err)
	}
	assertYellow(m.OutboundsRankingHistory("")["active"])
	probe, err := m.ProbeActiveOutbound(m.ctx, "active")
	if err != nil || !m.PublishActiveProbePresentation(probe) {
		t.Fatalf("active probe failed: %v", err)
	}
	assertYellow(&probe.History)
	if heads.Load() != 4 {
		t.Fatalf("manual and active probes must both repeat the configured HEAD, got %d", heads.Load())
	}
	assertYellow(m.OutboundsHistory("")["active"])
	assertYellow(m.OutboundsRankingHistory("")["active"])

	// A captive portal returning 200 cannot rescue a failed API check.
	internetStatus.Store(http.StatusOK)
	probe, err = m.ProbeActiveOutbound(m.ctx, "active")
	if err == nil || probe.History.Success || probe.History.InternetDelay != 0 || !m.PublishActiveProbePresentation(probe) {
		t.Fatalf("portal response qualified: %+v", probe)
	}
	if h := m.OutboundsHistory("")["active"]; h.InternetDelay != 0 || h.Success {
		t.Fatalf("stale yellow status: %+v", h)
	}
	assertYellow(m.OutboundsRankingHistory("")["active"])
	m.beginCheckGeneration(2, []string{"active"}, "test")
	if h := m.OutboundsHistory("")["active"]; h.InternetDelay != 0 || h.URLTestStatus != urltest.StatusChecking {
		t.Fatalf("stale result after generation reset: %+v", h)
	}
	apiStatus.Store(http.StatusOK)
	m.executeManualRefreshTarget(m.ctx, 2, "active")
	if h := m.OutboundsRankingHistory("")["active"]; !h.Success || h.InternetDelay != 0 {
		t.Fatalf("API recovery did not clear the warning: %+v", h)
	}
}

func TestInternetDelayDoesNotPromoteFailure(t *testing.T) {
	m := newActiveProbePresentationTestMonitor(t, adapter.URLTestHistory{})
	failure := m.newTaskErrorOutcome("active", 1, false, true, context.DeadlineExceeded)
	failure.history.InternetDelay = 78
	m.applyResult(failure)
	if h := m.OutboundsHistory("")["active"]; h.InternetDelay != 0 || h.Success || h.URLTestStatus != urltest.StatusFailed {
		t.Fatalf("failed result retained stale Cloudflare latency: %+v", h)
	}
	if h := m.OutboundsRankingHistory("")["active"]; h.Success || h.Delay != TimeoutDelay || h.URLTestStatus != urltest.StatusFailed {
		t.Fatalf("promoted failed sample: %+v", h)
	}
	partial := adapter.URLTestHistory{Time: time.Now(), Delay: 67, InternetDelay: 78, Success: true}
	if h := normalizeTerminalHistory("active", partial, nil); h.Success || h.InternetDelay != 0 {
		t.Fatalf("accepted mismatched Cloudflare proof: %+v", h)
	}
}

func TestInternetOnlyChangingTargetDoesNotAddVolatility(t *testing.T) {
	green := adapter.URLTestHistory{Time: time.Now(), Delay: 80, Success: true}
	yellow := adapter.URLTestHistory{Time: time.Now(), Delay: 370, InternetDelay: 370, Success: true}
	applyProbeEvidence("active", &yellow, green)
	if yellow.VolatilityPenalty != 0 || yellow.HealthScore != 60 {
		t.Fatalf("different destinations counted as jitter: %+v", yellow)
	}
	applyProbeEvidence("active", &green, yellow)
	if green.VolatilityPenalty != 0 || green.HealthScore != 100 {
		t.Fatalf("recovered API retained a penalty: %+v", green)
	}
}

type stalledMetadataOutbound struct {
	*activeProbeTestOutbound
	release   <-chan struct{}
	attempted atomic.Bool
}

func (o *stalledMetadataOutbound) DialContext(ctx context.Context, network string, dst M.Socksaddr) (net.Conn, error) {
	if dst.Fqdn == "probe.invalid" {
		return o.activeProbeTestOutbound.DialContext(ctx, network, dst)
	}
	o.attempted.Store(true)
	<-o.release
	return nil, errors.New("released")
}

func TestMetadataTimeoutKeepsSuccessfulPing(t *testing.T) {
	m := newActiveProbePresentationTestMonitor(t, adapter.URLTestHistory{})
	release := make(chan struct{})
	defer close(release)
	out := &stalledMetadataOutbound{activeProbeTestOutbound: newActiveProbeTestOutbound("active"), release: release}
	m.outbounds["active"].outbound = out
	m.urls = []string{"http://probe.invalid/health"}
	h, err, hardStop := runURLTestWithHardTimeout(m.ctx, 500*time.Millisecond, func(ctx context.Context) (adapter.URLTestHistory, error) {
		return m.tester(ctx, "active")
	})
	if !out.attempted.Load() || err != nil || hardStop || !h.Success || h.Delay == 0 || h.Delay >= TimeoutDelay || h.IpInfo != nil {
		t.Fatalf("metadata wait lost ping: history=%+v err=%v hardStop=%t", h, err, hardStop)
	}
}
