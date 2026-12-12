package hysteria2

import (
	"bytes"
	"io"
	"net"
	"testing"

	qtls "github.com/sagernet/sing-quic"
	"github.com/sagernet/sing/common"
	N "github.com/sagernet/sing/common/network"
)

type finalRead struct {
	net.Conn
	data string
	err  error
}

func (c *finalRead) Read(p []byte) (int, error) { return copy(p, c.data), c.err }
func (c *finalRead) NeedHandshake() bool        { return true }

func TestHysteriaStreamFinalRead(t *testing.T) {
	last := &finalRead{data: "last record", err: qtls.WrapError(io.EOF)}
	c := &streamConn{last}
	var b bytes.Buffer
	if n, err := b.ReadFrom(c); n != int64(len(last.data)) || err != nil || b.String() != last.data {
		t.Fatalf("lost final record: %d %v", n, err)
	}
	if early, ok := common.Cast[N.EarlyConn](c); !ok || !early.NeedHandshake() {
		t.Fatal("lost lazy handshake")
	}
	for _, original := range []error{qtls.WrapError(io.ErrUnexpectedEOF), qtls.WrapError(net.ErrClosed), nil} {
		last.err = original
		if _, err := c.Read(make([]byte, 16)); err != original {
			t.Fatal("changed non-FIN result")
		}
	}
	last.data = ""
	last.err = qtls.WrapError(io.EOF)
	if _, err := c.Read(make([]byte, 16)); err != last.err {
		t.Fatal("changed empty read before data")
	}
}
