package urltest

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/service"
)

type localDelayDialer struct {
	N.Dialer
	plain, secure string
	dials         atomic.Int32
}

func (d *localDelayDialer) DialContext(ctx context.Context, network string, dst M.Socksaddr) (net.Conn, error) {
	d.dials.Add(1)
	addr := d.secure
	if dst.Port == 80 {
		addr = d.plain
	}
	return (&net.Dialer{}).DialContext(ctx, network, addr)
}

func localDelayTest(t *testing.T, handler http.HandlerFunc) (context.Context, *localDelayDialer) {
	t.Helper()
	pub, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	cert := &x509.Certificate{
		SerialNumber: big.NewInt(1), DNSNames: []string{"api.zeon-vps.online", "cp.cloudflare.com", "delay.test"},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour),
	}
	der, err := x509.CreateCertificate(rand.Reader, cert, cert, pub, key)
	if err != nil {
		t.Fatal(err)
	}
	secure := httptest.NewUnstartedServer(handler)
	secure.TLS = &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}}
	secure.StartTLS()
	t.Cleanup(secure.Close)
	plain := httptest.NewServer(handler)
	t.Cleanup(plain.Close)
	pool := x509.NewCertPool()
	pool.AddCert(secure.Certificate())
	ctx := service.ContextWith[adapter.CertificateStore](context.Background(), localProbeRoots{roots: pool})
	return ContextWithIsUnifiedDelay(ctx), &localDelayDialer{plain: plain.Listener.Addr().String(), secure: secure.Listener.Addr().String()}
}

func TestMeasureZeonUsesOnlySecondCustomHEAD(t *testing.T) {
	for _, scheme := range []string{"http", "https"} {
		t.Run(scheme, func(t *testing.T) {
			var heads atomic.Int32
			const warmup = 300 * time.Millisecond
			ctx, d := localDelayTest(t, func(w http.ResponseWriter, r *http.Request) {
				switch r.Host + r.URL.Path {
				case "api.zeon-vps.online/health":
					w.WriteHeader(http.StatusOK)
				case "delay.test/check":
					if r.Method != http.MethodHead || (r.TLS != nil) != (scheme == "https") {
						t.Errorf("unexpected custom request: method=%s TLS=%v", r.Method, r.TLS != nil)
					}
					if heads.Add(1) == 1 {
						time.Sleep(warmup)
					} else {
						// Distinguish the warm measurement from the near-instant API response.
						time.Sleep(25 * time.Millisecond)
					}
					w.WriteHeader(http.StatusNoContent)
				default:
					t.Errorf("unexpected destination %s", r.Host)
				}
			})
			start := time.Now()
			ms, yellow, err := MeasureZeon(ctx, d, scheme+"://delay.test/check")
			// Even allowing all other overhead, adding a fixed penalty or
			// counting the first request would exceed this measured budget.
			maxMS := (time.Since(start) - warmup).Milliseconds()
			if err != nil || yellow || ms < 25 || int64(ms) > maxMS || heads.Load() != 2 || d.dials.Load() != 2 {
				t.Fatalf("delay=%d yellow=%v err=%v heads=%d dials=%d", ms, yellow, err, heads.Load(), d.dials.Load())
			}
		})
	}
}

func TestMeasureZeonVerifiedTargets(t *testing.T) {
	for _, tc := range []struct {
		name, target               string
		api                        int
		close, yellow              bool
		apiRequests, cloudRequests int32
	}{
		{"API reused", ZeonHealthURL, 200, false, false, 2, 0},
		{"Cloudflare reused", ZeonInternetURL, 200, false, false, 1, 2},
		{"closed socket keeps first sample", ZeonHealthURL, 200, true, false, 1, 0},
		{"API unavailable", "", 503, false, true, 1, 2},
		{"API stalls", "", 0, false, true, 1, 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var api, cloud atomic.Int32
			ctx, d := localDelayTest(t, func(w http.ResponseWriter, r *http.Request) {
				if r.Method != http.MethodGet {
					t.Errorf("unexpected method %s", r.Method)
				}
				switch r.Host + r.URL.Path {
				case "api.zeon-vps.online/health":
					api.Add(1)
					if tc.api == 0 {
						<-r.Context().Done()
						return
					}
					if tc.close {
						w.Header().Set("Connection", "close")
					}
					w.WriteHeader(tc.api)
				case "cp.cloudflare.com/generate_204":
					cloud.Add(1)
					w.WriteHeader(http.StatusNoContent)
				default:
					t.Errorf("unexpected destination %s", r.Host)
				}
			})
			if tc.api == 0 {
				var cancel context.CancelFunc
				ctx, cancel = context.WithTimeout(ctx, 750*time.Millisecond)
				defer cancel()
			}
			ms, yellow, err := MeasureZeon(ctx, d, tc.target)
			wantDials := min(tc.apiRequests, 1) + min(tc.cloudRequests, 1)
			if err != nil || ms == 0 || yellow != tc.yellow || d.dials.Load() != wantDials ||
				api.Load() != tc.apiRequests || cloud.Load() != tc.cloudRequests {
				t.Fatalf("delay=%d yellow=%v err=%v dials=%d API=%d Cloudflare=%d", ms, yellow, err, d.dials.Load(), api.Load(), cloud.Load())
			}
		})
	}
}

func TestMeasureZeonKeepsCloudflareProofWhenRepeatStalls(t *testing.T) {
	var cloud atomic.Int32
	ctx, d := localDelayTest(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.Host {
		case "api.zeon-vps.online":
			w.WriteHeader(http.StatusServiceUnavailable)
		case "cp.cloudflare.com":
			if cloud.Add(1) == 1 {
				w.WriteHeader(http.StatusNoContent)
				return
			}
			<-r.Context().Done()
		}
	})
	ctx, cancel := context.WithTimeout(ctx, 750*time.Millisecond)
	defer cancel()
	ms, yellow, err := MeasureZeon(ctx, d, ZeonInternetURL)
	if err != nil || !yellow || ms == 0 || cloud.Load() != 2 || d.dials.Load() != 2 {
		t.Fatalf("delay=%d yellow=%v err=%v Cloudflare=%d dials=%d", ms, yellow, err, cloud.Load(), d.dials.Load())
	}
}

func TestMeasureZeonFallsBackToWarmAPIWhenCustomFails(t *testing.T) {
	for _, status := range []int{http.StatusMethodNotAllowed, http.StatusOK} {
		var api, custom atomic.Int32
		ctx, d := localDelayTest(t, func(w http.ResponseWriter, r *http.Request) {
			switch r.Host {
			case "delay.test":
				custom.Add(1)
				w.Header().Set("Connection", "close")
				w.WriteHeader(status)
			case "api.zeon-vps.online":
				api.Add(1)
				w.WriteHeader(http.StatusOK)
			default:
				t.Errorf("unexpected destination %s", r.Host)
			}
		})
		ms, yellow, err := MeasureZeon(ctx, d, "https://delay.test/check")
		if err != nil || ms == 0 || yellow || api.Load() != 2 || custom.Load() != 1 || d.dials.Load() != 2 {
			t.Fatalf("status=%d delay=%d yellow=%v err=%v api=%d custom=%d dials=%d", status, ms, yellow, err, api.Load(), custom.Load(), d.dials.Load())
		}
	}
}

func TestMeasureZeonCustomSuccessCannotAdmitServer(t *testing.T) {
	var heads atomic.Int32
	customReady := make(chan struct{})
	ctx, d := localDelayTest(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.Host {
		case "delay.test":
			w.WriteHeader(http.StatusOK)
			if heads.Add(1) == 2 {
				close(customReady)
			}
		case "api.zeon-vps.online":
			select {
			case <-customReady:
			case <-r.Context().Done():
				return
			}
			w.WriteHeader(http.StatusServiceUnavailable)
		case "cp.cloudflare.com":
			w.WriteHeader(http.StatusOK) // Captive portal, not the required 204.
		}
	})
	ms, yellow, err := MeasureZeon(ctx, d, "https://delay.test/check")
	if err == nil || ms != 0 || yellow || heads.Load() != 2 || d.dials.Load() != 3 {
		t.Fatalf("delay=%d yellow=%v err=%v heads=%d dials=%d", ms, yellow, err, heads.Load(), d.dials.Load())
	}
}
