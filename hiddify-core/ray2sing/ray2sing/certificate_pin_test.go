package ray2sing

import (
	"strings"
	"testing"

	"github.com/sagernet/sing-box/option"
)

func TestPeerCertPinURI(t *testing.T) {
	pin := strings.Repeat("ab", 32)
	for _, tc := range []struct {
		parse  ParserFunc
		prefix string
	}{
		{VlessSingbox, "vless://demo@node.example:443?security=tls&allowInsecure=1&pinnedPeerCertSha256="},
		{Hysteria2Singbox, "hy2://demo@node.example:443?insecure=1&pinSHA256="},
	} {
		out, err := tc.parse(tc.prefix + pin)
		if err != nil {
			t.Fatal(err)
		}
		cfg := out.Options.(option.OutboundTLSOptionsWrapper).TakeOutboundTLSOptions()
		if cfg.Insecure || cfg.PinnedPeerCertSHA256 == nil || *cfg.PinnedPeerCertSHA256 != pin {
			t.Fatal("lost pin")
		}
		for _, invalid := range []string{"", "bad", "%gg", pin + "&pinSHA256=" + pin} {
			if _, err = tc.parse(tc.prefix + invalid); err == nil {
				t.Fatal("accepted invalid pin")
			}
		}
	}
	if _, err := VlessSingbox("vless://demo@node.example:443?pinSHA256=" + pin); err == nil {
		t.Fatal("accepted pin without TLS")
	}
}
