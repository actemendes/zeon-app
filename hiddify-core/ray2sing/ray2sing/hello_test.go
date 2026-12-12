package ray2sing

import (
	"testing"

	"github.com/sagernet/sing-box/option"
)

func TestHelloVlessOptions(t *testing.T) {
	o, err := VlessSingbox("vless://demo@node.example:443?security=tls&type=grpc&sni=edge.example&xrayHello=10-20%2C0")
	if err != nil {
		t.Fatal(err)
	}
	v := o.Options.(*option.VLESSOutboundOptions)
	if v.XrayHello != "10-20,0" || v.TLS == nil || !v.TLS.Enabled || v.TLS.Insecure || v.TLS.ServerName != "edge.example" {
		t.Fatal("lost fragment or TLS verification settings")
	}
}
