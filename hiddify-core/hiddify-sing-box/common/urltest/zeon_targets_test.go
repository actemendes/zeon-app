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
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
	"github.com/sagernet/sing/service"
)

type localProbeDialer struct {
	N.Dialer
	addr string
}

func (d localProbeDialer) DialContext(ctx context.Context, network string, target M.Socksaddr) (net.Conn, error) {
	if network != "tcp" || (target.String() != "api.zeon-vps.online:443" && target.String() != "cp.cloudflare.com:443") {
		panic("unexpected probe destination")
	}
	return (&net.Dialer{}).DialContext(ctx, network, d.addr)
}

type localProbeRoots struct {
	adapter.CertificateStore
	roots *x509.CertPool
}

func (s localProbeRoots) Pool() *x509.CertPool { return s.roots }

func TestZeonTargets(t *testing.T) {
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
	for _, tc := range []struct {
		name              string
		api, cloud        int
		apiOK, internetOK bool
	}{
		{"both", 200, 204, true, true},
		{"internet only", 503, 204, false, true},
		{"captive portal", 200, 200, true, false},
		{"redirect", 302, 302, false, false},
		{"api stalls", 0, 204, false, true},
		{"cloudflare stalls", 200, 0, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Method != http.MethodGet {
					t.Error("expected GET")
				}
				code := tc.api
				switch r.Host + r.URL.Path {
				case "api.zeon-vps.online/health":
				case "cp.cloudflare.com/generate_204":
					code = tc.cloud
				default:
					t.Error("unexpected endpoint")
				}
				if code == 0 {
					<-r.Context().Done()
					return
				}
				w.WriteHeader(code)
			}))
			srv.TLS = &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}}
			srv.StartTLS()
			defer srv.Close()
			ctx, cancel := context.WithTimeout(context.Background(), time.Second)
			defer cancel()
			ctx = service.ContextWith[adapter.CertificateStore](ctx, localProbeRoots{roots: pool})
			api, cf, apiErr, cfErr := CheckZeonTargets(ctx, localProbeDialer{addr: srv.Listener.Addr().String()})
			if (api > 0) != tc.apiOK || (cf > 0) != tc.internetOK || (apiErr == nil) != tc.apiOK || (cfErr == nil) != tc.internetOK {
				t.Fatalf("api=%d (%v), cloudflare=%d (%v)", api, apiErr, cf, cfErr)
			}
		})
	}
}
