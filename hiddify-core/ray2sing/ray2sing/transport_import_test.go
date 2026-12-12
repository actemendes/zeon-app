package ray2sing

import (
	"encoding/base64"
	"net/url"
	"strings"
	"testing"

	"github.com/sagernet/sing-box/option"
)

func TestDownloadTransport(t *testing.T) {
	for _, name := range []string{"xhttp", "splithttp"} {
		extra := `{"downloadSettings":{"address":"down.example","port":8443,"security":"tls","tlsSettings":{"serverName":"sni.example"},"` + name + `Settings":{"host":"cdn.example","path":"/download","extra":{"headers":{"X-Check":"yes"},"noSSEHeader":true}}}}`
		out, err := VlessSingbox("vless://demo@up.example:443?type=" + name + "&path=/upload&mode=packet-up&extra=" + url.QueryEscape(extra))
		if err != nil {
			t.Fatal(err)
		}
		tr := out.Options.(*option.VLESSOutboundOptions).Transport.XHTTPOptions
		d := tr.Download
		if tr.Path != "/upload" || tr.Mode != "packet-up" || d == nil || d.Server != "down.example" || d.ServerPort != 8443 || d.Path != "/download" || d.Host != "cdn.example" || !d.NoSSEHeader || d.Headers["X-Check"] != "yes" || d.TLS == nil || !d.TLS.Enabled || d.TLS.ServerName != "sni.example" {
			t.Fatal("download settings lost")
		}
	}
}

func TestRejectLossyDownload(t *testing.T) {
	for _, option := range []string{
		`"security":"tls"`,
		`"security":"tls","tlsSettings":{"pinnedPeerCertSha256":"unsupported"}`,
		`"security":"reality","realitySettings":{}`,
		`"network":"grpc"`,
		`"network":"xhttp","xhttpSettings":{"extra":{"downloadSettings":{}}}`,
	} {
		extra := `{"downloadSettings":{"address":"down.example","port":443,` + option + `}}`
		if _, err := getTransportOptions(map[string]string{"type": "xhttp", "extra": extra}); err == nil {
			t.Fatal("unsafe download accepted")
		}
	}
}

func TestUpgradeHeaders(t *testing.T) {
	for _, network := range []string{"ws", "httpupgrade"} {
		params := map[string]string{"type": network, "host": "front.example", "headers": `{"X-Check":"Token"}`}
		tr, err := getTransportOptions(params)
		if err != nil {
			t.Fatal(err)
		}
		host, headers := tr.HTTPUpgradeOptions.Host, tr.HTTPUpgradeOptions.Headers
		if network == "ws" {
			headers = tr.WebsocketOptions.Headers
			host = headers.Build().Get("Host")
		}
		if host != "front.example" || headers.Build().Get("X-Check") != "Token" {
			t.Fatal("header lost")
		}
		for _, bad := range []string{`{"Host":"other"}`, `{"X-Check":"a\r\nb"}`, `{"X-C":"a","x-c":"b"}`} {
			params["headers"] = bad
			if _, err := getTransportOptions(params); err == nil {
				t.Fatal("malformed header accepted")
			}
		}
	}
}

func TestVMessKeyCase(t *testing.T) {
	body := `{"add":"node.example","port":"443","id":"fixture","net":"grpc","tls":"tls","allowInsecure":true,"serviceName":"Api","packetEncoding":"packetaddr"}`
	out, err := VmessSingbox("vmess://" + base64.StdEncoding.EncodeToString([]byte(body)))
	if err != nil {
		t.Fatal(err)
	}
	v := out.Options.(*option.VMessOutboundOptions)
	if v.TLS == nil || !v.TLS.Insecure || v.PacketEncoding != "packetaddr" || v.Transport.GRPCOptions.ServiceName != "Api" {
		t.Fatal("VMess options lost")
	}
}

func TestCredentialsAreOpaque(t *testing.T) {
	value := base64.RawURLEncoding.EncodeToString([]byte("method:one:two"))
	ss, err := ParseUrl("ss://"+value+"@node.example:443", 0)
	if err != nil || ss.Username != "method" || ss.Password != "one:two" {
		t.Fatal("SIP002 password changed")
	}
	for _, scheme := range []string{"trojan", "hy2"} {
		secret := base64.StdEncoding.EncodeToString([]byte("opaque:string"))
		u, err := ParseUrl(strings.Join([]string{scheme, "://", secret, "@node.example:443"}, ""), 0)
		if err != nil || u.Username != secret || u.Password != "" {
			t.Fatal("opaque password changed")
		}
	}
}
