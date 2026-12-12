//go:build with_utls

package tls

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"math/big"
	"strings"
	"testing"
	"time"

	utls "github.com/metacubex/utls"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/logger"
)

func TestPeerCertPin(t *testing.T) {
	pub, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	makeCert := func(serial int64, parent *x509.Certificate) *x509.Certificate {
		t.Helper()
		c := &x509.Certificate{
			SerialNumber:          big.NewInt(serial),
			NotBefore:             now.Add(-time.Hour),
			NotAfter:              now.Add(time.Hour),
			BasicConstraintsValid: true,
		}
		if parent == nil {
			c.IsCA, c.KeyUsage = true, x509.KeyUsageCertSign
			parent = c
		} else {
			c.DNSNames = []string{"node.example"}
		}
		raw, err := x509.CreateCertificate(rand.Reader, c, parent, pub, key)
		if err != nil {
			t.Fatal(err)
		}
		cert, err := x509.ParseCertificate(raw)
		if err != nil {
			t.Fatal(err)
		}
		return cert
	}
	ca := makeCert(1, nil)
	leaf := makeCert(2, ca)
	other := makeCert(3, ca) // same public key, different certificate
	hash := func(cert *x509.Certificate) string {
		sum := sha256.Sum256(cert.Raw)
		return hex.EncodeToString(sum[:])
	}
	pin := hash(leaf)
	opts := option.OutboundTLSOptions{Enabled: true, PinnedPeerCertSHA256: &pin}
	standard, err := NewSTDClient(context.Background(), logger.NOP(), "node.example", opts)
	if err != nil {
		t.Fatal(err)
	}
	opts.UTLS = &option.OutboundUTLSOptions{Enabled: true, Fingerprint: "firefox"}
	browser, err := NewUTLSClient(context.Background(), logger.NOP(), "node.example", opts)
	if err != nil {
		t.Fatal(err)
	}
	for _, cert := range []*x509.Certificate{leaf, other, nil} {
		chain := []*x509.Certificate{cert}
		a := standard.(*STDClientConfig).config.VerifyConnection(tls.ConnectionState{PeerCertificates: chain})
		b := browser.(*UTLSClientConfig).config.VerifyConnection(utls.ConnectionState{PeerCertificates: chain})
		if (a == nil) != (cert == leaf) || (b == nil) != (cert == leaf) {
			t.Fatalf("unexpected pin result: %v / %v", a, b)
		}
	}
	pin = hash(ca)
	for _, name := range []string{"node.example", "wrong.example", ""} {
		verify, err := peerCertificateVerifier(opts, name, nil)
		if err != nil {
			t.Fatal(err)
		}
		if (verify([]*x509.Certificate{leaf, ca}) == nil) != (name == "node.example") {
			t.Fatal("CA pin did not enforce the name")
		}
	}
	if _, err := option.ParsePeerCertSHA256(strings.Repeat("AA:", 31) + "AA"); err != nil {
		t.Fatal(err)
	}
	for _, invalid := range []string{"", "garbage", strings.Repeat("0", 63), strings.Repeat("00:", 30) + "000:0"} {
		pin = invalid
		if _, err := peerCertificateVerifier(opts, "node.example", nil); err == nil {
			t.Fatal("accepted malformed pin")
		}
	}
}
