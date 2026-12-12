//go:build with_utls

package tls

import (
	"bytes"
	"context"
	"crypto/mlkem"
	"encoding/base64"
	"slices"
	"strings"
	"testing"

	"github.com/sagernet/sing-box/option"

	utls "github.com/metacubex/utls"
)

func TestRealityHybridClientHello(t *testing.T) {
	for _, fingerprint := range []string{"chrome", "firefox", "hellofirefox_120", "HelloFirefox_120", "edge", "safari", "360", "qq", "ios", "android", "random", "randomized"} {
		t.Run(fingerprint, func(t *testing.T) {
			id, err := uTLSClientHelloID(fingerprint)
			if err != nil {
				t.Fatal(err)
			}
			cfg := &utls.Config{ServerName: "test.invalid", SessionTicketsDisabled: true, NextProtos: []string{"h2"}}
			client, err := newHybridClientHello(nil, cfg, id)
			if err != nil {
				t.Fatal(err)
			}
			hello := client.HandshakeState.Hello
			if !slices.Contains(hello.SupportedVersions, utls.VersionTLS13) || !slices.Equal(hello.AlpnProtocols, []string{"h2"}) {
				t.Fatal("expected TLS 1.3 and the configured ALPN")
			}
			groups := slices.DeleteFunc(slices.Clone(hello.SupportedCurves), realityGreaseGroup)
			shares := slices.DeleteFunc(slices.Clone(hello.KeyShares), func(s utls.KeyShare) bool {
				return realityGreaseGroup(s.Group)
			})
			if len(groups) < 2 || groups[0] != utls.X25519MLKEM768 || groups[1] != utls.X25519 ||
				len(shares) < 2 || shares[0].Group != groups[0] || shares[1].Group != groups[1] {
				t.Fatal("hybrid share must precede the classical authentication share")
			}
			keys := client.HandshakeState.State13.KeyShareKeys
			if keys == nil || keys.Ecdhe == nil || keys.Mlkem == nil || keys.MlkemEcdhe == nil ||
				len(shares[0].Data) != mlkem.EncapsulationKeySize768+32 ||
				!bytes.Equal(shares[0].Data[mlkem.EncapsulationKeySize768:], keys.MlkemEcdhe.PublicKey().Bytes()) ||
				!bytes.Equal(shares[1].Data, keys.Ecdhe.PublicKey().Bytes()) {
				t.Fatal("advertised key shares do not match the live connection keys")
			}
			// HandshakeContext serializes the hello once more after REALITY
			// authenticates it. The authenticated bytes must remain stable.
			raw := bytes.Clone(hello.Raw)
			if len(raw) < 71 || raw[38] != 32 || !bytes.Contains(raw, shares[0].Data) {
				t.Fatal("invalid serialized REALITY ClientHello")
			}
			if err := client.BuildHandshakeState(); err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(raw, client.HandshakeState.Hello.Raw) {
				t.Fatal("ClientHello changed after authentication")
			}
		})
	}
}

func TestHelloHybridFirefoxClone(t *testing.T) {
	cfg, err := NewUTLSClient(context.Background(), nil, "test.invalid", option.OutboundTLSOptions{
		Enabled: true,
		ALPN:    []string{"h2"},
		UTLS:    &option.OutboundUTLSOptions{Enabled: true, Fingerprint: "firefox", HybridKeyShare: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	clone := cfg.Clone().(*UTLSClientConfig)
	if clone.config.InsecureSkipVerify || clone.ServerName() != "test.invalid" {
		t.Fatal("lost server verification")
	}
	client, err := clone.Client(nil)
	if err != nil {
		t.Fatal(err)
	}
	hello := client.(*utlsALPNWrapper).HandshakeState.Hello
	if len(hello.KeyShares) < 2 || hello.KeyShares[0].Group != utls.X25519MLKEM768 ||
		hello.KeyShares[1].Group != utls.X25519 || !slices.Equal(hello.AlpnProtocols, []string{"h2"}) {
		t.Fatal("lost hybrid key shares or gRPC ALPN")
	}
}

func TestRealityShortIDBounds(t *testing.T) {
	for _, tc := range []struct {
		id    string
		valid bool
	}{
		{"", true},
		{strings.Repeat("ab", 8), true},
		{strings.Repeat("ab", 9), false},
		{"abc", false},
	} {
		_, err := NewRealityClient(context.Background(), nil, "test.invalid", option.OutboundTLSOptions{
			Enabled: true,
			UTLS:    &option.OutboundUTLSOptions{Enabled: true, Fingerprint: "firefox"},
			Reality: &option.OutboundRealityOptions{Enabled: true, PublicKey: base64.RawURLEncoding.EncodeToString(make([]byte, 32)), ShortID: tc.id},
		})
		if (err == nil) != tc.valid {
			t.Errorf("short ID length %d: unexpected validation result: %v", len(tc.id), err)
		}
	}
}
