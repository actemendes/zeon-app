package xhttp

import (
	"context"
	"encoding/base64"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/sagernet/sing-box/common/xray/buf"
	"github.com/sagernet/sing-box/common/xray/json/badoption"
	"github.com/sagernet/sing-box/option"
)

func TestXHTTPPacketRequest(t *testing.T) {
	const endpoint = "https://test.invalid/base/?existing=true"
	msg := strings.Repeat("xyz", 60)
	packet := func() buf.MultiBuffer {
		b := buf.New()
		if _, err := b.Write([]byte(msg)); err != nil {
			t.Fatal(err)
		}
		return buf.MultiBuffer{b}
	}
	req, err := packetRequest(context.Background(), &option.V2RayXHTTPBaseOptions{}, endpoint, "session", "42", packet())
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(req.Body)
	if err != nil || req.Method != "POST" || req.URL.Path != "/base/session/42" || string(body) != msg || req.ContentLength != int64(len(msg)) {
		t.Fatal("legacy request changed")
	}
	o := &option.V2RayXHTTPBaseOptions{
		SessionIDPlacement: "cookie", SessionIDKey: "sid", SeqPlacement: "query", SeqKey: "n", UplinkHTTPMethod: "GET", UplinkDataPlacement: "header", UplinkDataKey: "X-Part", UplinkChunkSize: &badoption.Range{From: 64, To: 64},
		XPaddingObfsMode: true, XPaddingPlacement: "query", XPaddingKey: "pad", XPaddingMethod: "tokenish",
	}
	req, err = packetRequest(context.Background(), o, endpoint, "session", "42", packet())
	if err != nil {
		t.Fatal(err)
	}
	cookie, err := req.Cookie("sid")
	q := req.URL.Query()
	if err != nil || cookie.Value != "session" || q.Get("n") != "42" || q.Get("existing") != "true" || q.Get("pad") == "" || req.Method != "GET" || req.Body != nil || req.URL.Path != "/base/" {
		t.Fatal("incorrect packet metadata")
	}
	encoded := req.Header.Get("X-Part-0") + req.Header.Get("X-Part-1") + req.Header.Get("X-Part-2") + req.Header.Get("X-Part-3")
	if encoded != base64.RawURLEncoding.EncodeToString([]byte(msg)) {
		t.Fatal("incorrect packet chunks")
	}
	o.SessionIDPlacement = "query"
	o.SeqPlacement = "query"
	download, _ := http.NewRequest(http.MethodGet, endpoint, nil)
	if err := applyMetadata(download, o, "session", ""); err != nil || download.URL.Query().Get("sid") != "session" || download.URL.Query().Has("n") {
		t.Fatal("incorrect download metadata")
	}
	o.UplinkDataPlacement = "invalid"
	if _, err = packetRequest(context.Background(), o, endpoint, "s", "1", packet()); err == nil {
		t.Fatal("accepted invalid placement")
	}
}
