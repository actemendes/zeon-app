package v2raywebsocket

import (
	"context"
	"testing"

	"github.com/sagernet/sing-box/option"
	M "github.com/sagernet/sing/common/metadata"
)

func TestProfileQuery(t *testing.T) {
	server := M.ParseSocksaddr("node.example:443")
	for path, expected := range map[string]string{
		"":                           "/",
		"endpoint?key=a%2Fb&k=1&k=2": "/endpoint?key=a%2Fb&k=1&k=2",
		"/a%2Fb%3Fvalue?x=1+2":       "/a%2Fb%3Fvalue?x=1+2",
		"//other.example/path":       "//other.example/path",
		"/path?":                     "/path?",
	} {
		c, err := NewClient(context.Background(), nil, server, option.V2RayWebsocketOptions{Path: path}, nil)
		if err != nil {
			t.Fatal(err)
		}
		u := c.(*Client).requestURL
		if u.RequestURI() != expected || u.Host != server.String() {
			t.Fatalf("unexpected target for %q: %s", path, u.String())
		}
	}
	for _, invalid := range []string{"/bad%xx", "/a?x=1\r\nBad: true", "/bad?x=1 2"} {
		if _, err := NewClient(context.Background(), nil, server, option.V2RayWebsocketOptions{Path: invalid}, nil); err == nil {
			t.Fatal("accepted invalid request target")
		}
	}
}
