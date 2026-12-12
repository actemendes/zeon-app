package v2ray

import (
	"context"
	"encoding/pem"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/sagernet/sing-box/common/tls"
	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

func TestGRPCAuthorityPreservesTLSName(t *testing.T) {
	for _, tc := range []struct {
		name string
		lite bool
	}{{"default", false}, {"lite", true}} {
		t.Run(tc.name, func(t *testing.T) {
			const authority = "route.invalid:8443"
			const serverName = "example.com" // httptest certificate SAN
			observed := make(chan [3]string, 1)
			server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				observed <- [3]string{r.Host, r.TLS.ServerName, r.URL.Path}
				w.Header().Set("Content-Type", "application/grpc")
				w.Header().Set("Grpc-Status", "0")
				w.WriteHeader(http.StatusOK)
			}))
			server.EnableHTTP2 = true
			server.StartTLS()
			defer server.Close()

			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})
			cfg, err := tls.NewSTDClient(ctx, nil, "", option.OutboundTLSOptions{
				ServerName:  serverName,
				Certificate: []string{string(cert)},
			})
			if err != nil {
				t.Fatal(err)
			}
			target := M.ParseSocksaddr(server.Listener.Addr().String())
			client, err := NewGRPCClient(ctx, N.SystemDialer, target, option.V2RayGRPCOptions{
				ServiceName: "fixture",
				Authority:   authority,
				ForceLite:   tc.lite,
			}, cfg)
			if err != nil {
				t.Fatal(err)
			}
			defer client.Close()
			conn, err := client.DialContext(ctx)
			if err != nil {
				t.Fatal(err)
			}
			defer conn.Close()
			select {
			case got := <-observed:
				if got != [3]string{authority, serverName, "/fixture/Tun"} {
					t.Fatalf("unexpected authority, SNI or service path: %q", got)
				}
			case <-ctx.Done():
				t.Fatal(ctx.Err())
			}
		})
	}
}
