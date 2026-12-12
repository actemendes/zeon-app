package tf

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"slices"
	"sync"
	"testing"
)

type helloWriter struct {
	net.Conn
	writes [][]byte
	failAt int
	sent   int
	err    error
}

func (w *helloWriter) Write(p []byte) (int, error) {
	w.writes = append(w.writes, bytes.Clone(p))
	if len(w.writes) == w.failAt {
		return w.sent, w.err
	}
	return len(p), nil
}

func helloFixture() []byte {
	// A minimal TLS ClientHello with an empty session ID and no extensions.
	p := []byte{22, 3, 1, 0, 45, 1, 0, 0, 41, 3, 3}
	p = append(p, make([]byte, 32)...)
	return append(p, 0, 0, 2, 0, 47, 1, 0)
}

func TestHelloRanges(t *testing.T) {
	for _, tc := range [][3]string{
		{"", "0", ""}, {"0", "0", ""}, {"0-1", "0", ""}, {"2-1", "0", ""},
		{"16385", "1", ""}, {"1", "101", ""}, {"1", "-1", ""}, {"1", "3-2", ""},
		{"1", "0", "0"}, {"1", "0", "1"}, {"1", "0", "65536"},
		{"1-2-3", "0", ""}, {"10,20", "0", ""}, {"1", "0", "2-3"},
	} {
		if _, err := ParseHello(tc[0], tc[1], tc[2]); err == nil {
			t.Errorf("accepted %q", tc)
		}
	}
	h, err := ParseHello("1", "1-100", "")
	if err != nil || h.limit != 21 {
		t.Fatalf("missing sleep bound: %v, %v", h, err)
	}
}

func TestHelloRecords(t *testing.T) {
	for _, tc := range []struct {
		size, delay, limit string
		want               []int
		writes             int
	}{
		{"10", "0", "", []int{10, 10, 10, 10, 5}, 1},
		{"10", "0", "2", []int{10, 35}, 1},
		{"10", "1-2", "3", []int{10, 10, 25}, 3},
		{"512", "0", "", []int{45}, 1},
		{"10-20", "0", "", nil, 1},
	} {
		h, err := ParseHello(tc.size, tc.delay, tc.limit)
		if err != nil {
			t.Fatal(err)
		}
		w := &helloWriter{}
		c := h.Wrap(w)
		tail := []byte{20, 3, 3, 0, 1, 1}
		p := append(helloFixture(), tail...)
		copyP := bytes.Clone(p)
		if n, err := c.Write(p); err != nil || n != len(p) || !bytes.Equal(p, copyP) {
			t.Fatalf("write %d, %v", n, err)
		}
		if len(w.writes) != tc.writes {
			t.Fatalf("unexpected write count: %d", len(w.writes))
		}
		wire := bytes.Join(w.writes, nil)
		var data []byte
		var sizes []int
		for len(wire) > len(tail) {
			if len(wire) < 5 || !bytes.Equal(wire[:3], p[:3]) {
				t.Fatal("wrong record header")
			}
			size := int(binary.BigEndian.Uint16(wire[3:5]))
			if size == 0 || size > len(wire)-5 {
				t.Fatal("invalid record length")
			}
			sizes = append(sizes, size)
			data = append(data, wire[5:5+size]...)
			wire = wire[5+size:]
		}
		if !bytes.Equal(data, p[5:50]) || !bytes.Equal(wire, tail) {
			t.Fatal("handshake or trailing data changed")
		}
		if tc.want != nil && !slices.Equal(sizes, tc.want) {
			t.Fatalf("record sizes %v, want %v", sizes, tc.want)
		}
		if tc.want == nil {
			for i, v := range sizes {
				if v > 20 || (v < 10 && i < len(sizes)-1) {
					t.Fatalf("sizes outside range: %v", sizes)
				}
			}
		}
	}
}

func TestHelloOnlyFirstCompleteWrite(t *testing.T) {
	h, _ := ParseHello("5", "0", "")
	for _, input := range [][]byte{
		{1}, helloFixture()[:17], {22, 3, 1, 0, 5, 1, 0, 0, 9, 0},
		append([]byte{23}, helloFixture()[1:]...), append([]byte{22, 3, 3, 0, 45, 2}, helloFixture()[6:]...),
	} {
		w := &helloWriter{}
		c := h.Wrap(w)
		for _, p := range [][]byte{input, helloFixture()} {
			if n, err := c.Write(p); n != len(p) || err != nil || !bytes.Equal(w.writes[len(w.writes)-1], p) {
				t.Fatal("altered unrelated write")
			}
		}
	}
}

func TestHelloPartialWrite(t *testing.T) {
	for _, tc := range []struct {
		delay            string
		call, sent, want int
		err              error
	}{
		{"0", 1, 2, 2, io.ErrClosedPipe},
		{"0", 1, 17, 15, nil}, // Inside the first inserted record header.
		{"0", 1, 37, 27, io.ErrClosedPipe},
		{"0", 1, 72, 52, io.ErrClosedPipe}, // Two tail bytes accepted.
		{"1", 2, 8, 18, io.ErrClosedPipe},
	} {
		h, _ := ParseHello("10", tc.delay, "")
		w := &helloWriter{failAt: tc.call, sent: tc.sent, err: tc.err}
		c := h.Wrap(w)
		n, err := c.Write(append(helloFixture(), 1, 2, 3))
		want := tc.err
		if want == nil {
			want = io.ErrShortWrite
		}
		if n != tc.want || !errors.Is(err, want) {
			t.Fatalf("wrote %d, %v; want %d, %v", n, err, tc.want, want)
		}
		if n, err = c.Write(helloFixture()); n != 0 || !errors.Is(err, want) || len(w.writes) != tc.call {
			t.Fatal("retried after partial frame")
		}
	}
}

func TestHelloConcurrentFirstWrite(t *testing.T) {
	h, _ := ParseHello("10", "0", "2")
	w := &helloWriter{}
	c := h.Wrap(w)
	var wg sync.WaitGroup
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if n, err := c.Write(helloFixture()); n != 50 || err != nil {
				t.Errorf("write %d: %v", n, err)
			}
		}()
	}
	wg.Wait()
	if len(w.writes) != 8 || len(w.writes[0]) != 55 {
		t.Fatal("first write not fragmented exactly once")
	}
	for _, p := range w.writes[1:] {
		if !bytes.Equal(p, helloFixture()) {
			t.Fatal("later write altered")
		}
	}
}
