package tf

import (
	"encoding/binary"
	"errors"
	"io"
	"math/rand/v2"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"
)

const maxHelloRecord = 1 << 14

type helloRange struct {
	lo, hi int
}

func parseHelloRange(s string, lower, upper int) (helloRange, error) {
	a, b, pair := strings.Cut(s, "-")
	if !pair {
		b = a
	}
	lo, err1 := strconv.ParseUint(a, 10, 16)
	hi, err2 := strconv.ParseUint(b, 10, 16)
	if err1 != nil || err2 != nil || int(lo) < lower || lo > hi || int(hi) > upper {
		return helloRange{}, errors.New("invalid TLS hello fragment range")
	}
	return helloRange{int(lo), int(hi)}, nil
}

func (r helloRange) pick() int {
	if r.lo == r.hi {
		return r.lo
	}
	return r.lo + rand.IntN(r.hi-r.lo+1)
}

// Hello controls record boundaries only. TLS still generates and verifies the
// entire handshake. A parsed configuration may be shared across connections.
type Hello struct {
	length, delay helloRange
	limit         int
}

// ParseHello accepts a byte count and a millisecond interval, each a number
// or an inclusive range. maxSplit counts records, including the remainder.
func ParseHello(length, delay, maxSplit string) (*Hello, error) {
	size, err := parseHelloRange(length, 1, maxHelloRecord)
	if err != nil {
		return nil, err
	}
	wait, err := parseHelloRange(delay, 0, 100)
	if err != nil {
		return nil, err
	}
	limit := maxHelloRecord
	if maxSplit != "" {
		n, err := strconv.ParseUint(maxSplit, 10, 16)
		if err != nil || n < 2 || n > maxHelloRecord {
			return nil, errors.New("invalid TLS hello record limit")
		}
		limit = int(n)
	}
	if wait.hi > 0 {
		// Bound cumulative requested sleep to two seconds, even when
		// the provider specifies single-byte fragments and no limit.
		limit = min(limit, 1+2000/wait.hi)
	}
	return &Hello{length: size, delay: wait, limit: limit}, nil
}

type helloConn struct {
	net.Conn
	mu      sync.Mutex
	pending *Hello
	failed  error
	closed  chan struct{}
	once    sync.Once
}

// Wrap applies this configuration to the first nonempty write only.
func (h *Hello) Wrap(conn net.Conn) net.Conn {
	if h == nil || h.length.lo == 0 {
		return conn
	}
	return &helloConn{Conn: conn, pending: h, closed: make(chan struct{})}
}

func (c *helloConn) Close() error {
	c.once.Do(func() { close(c.closed) })
	return c.Conn.Close()
}

func (c *helloConn) Write(p []byte) (int, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.failed != nil {
		return 0, c.failed
	}
	h := c.pending
	if h == nil || len(p) == 0 {
		return c.Conn.Write(p)
	}
	c.pending = nil
	// Require exactly one complete ClientHello in the first TLS record.
	// Leave partial handshakes and other record types untouched.
	if len(p) < 9 || p[0] != 22 || p[1] != 3 || p[5] != 1 {
		return c.Conn.Write(p)
	}
	size := int(binary.BigEndian.Uint16(p[3:5]))
	handshake := int(p[6])<<16 | int(p[7])<<8 | int(p[8])
	if size > maxHelloRecord || len(p) < 5+size || handshake == 0 || handshake+4 != size {
		return c.Conn.Write(p)
	}
	take := h.length.pick()
	if take >= size {
		return c.Conn.Write(p)
	}
	body, tail := p[5:5+size], p[5+size:]
	wire := make([]byte, 0, size+5*min(h.limit, (size+h.length.lo-1)/h.length.lo))
	for i := 1; ; i++ {
		wire = append(wire, p[:3]...)
		wire = binary.BigEndian.AppendUint16(wire, uint16(take))
		wire = append(wire, body[:take]...)
		body = body[take:]
		if len(body) == 0 {
			break
		}
		take = len(body)
		if i+1 < h.limit {
			take = min(take, h.length.pick())
		}
	}
	end := len(wire)
	// An unrelated, arbitrarily large tail must not force a large allocation.
	if len(tail) <= maxHelloRecord {
		wire = append(wire, tail...)
		tail = nil
	}
	for pos := 0; pos < end; {
		next := len(wire)
		if h.delay.hi > 0 {
			last := pos + 5 + int(binary.BigEndian.Uint16(wire[pos+3:]))
			if last < end {
				next = last
			}
		}
		n, err := c.Conn.Write(wire[pos:next])
		if n != next-pos && err == nil {
			err = io.ErrShortWrite
		}
		if err != nil {
			// A retry starting mid-record cannot restore the wire framing.
			c.failed = err
			return helloInputCount(wire[:end], pos+max(0, min(n, next-pos))), err
		}
		pos = next
		if pos < end {
			if wait := h.delay.pick(); wait > 0 {
				select {
				case <-time.After(time.Duration(wait) * time.Millisecond):
				case <-c.closed:
					c.failed = net.ErrClosed
					return helloInputCount(wire[:end], pos), c.failed
				}
			}
		}
	}
	if len(tail) != 0 {
		n, err := c.Conn.Write(tail)
		if n != len(tail) && err == nil {
			err = io.ErrShortWrite
		}
		return 5 + size + max(0, min(n, len(tail))), err
	}
	return len(p), nil
}

// Count original bytes accepted, excluding all inserted record headers.
func helloInputCount(records []byte, sent int) int {
	result := sent
	for pos := 5 + int(binary.BigEndian.Uint16(records[3:])); pos < sent && pos < len(records); {
		result -= min(5, sent-pos)
		pos += 5 + int(binary.BigEndian.Uint16(records[pos+3:]))
	}
	return result
}
