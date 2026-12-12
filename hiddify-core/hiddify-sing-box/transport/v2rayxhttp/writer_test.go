package xhttp

import (
	"bytes"
	"context"
	"io"
	"testing"
	"time"

	"github.com/sagernet/sing-box/common/xray/buf"
	"github.com/sagernet/sing-box/common/xray/json/badoption"
	"github.com/sagernet/sing-box/option"
)

func TestXHTTPPostLimit(t *testing.T) {
	for _, limit := range []int32{1, 4096, buf.Size, buf.Size + 1} {
		reader, writer := newUploadPipe(limit)
		payload := bytes.Repeat([]byte("abcdef"), min(int(limit), 3000))
		done := make(chan error, 1)
		go func() {
			n, err := writer.Write(payload)
			if n != len(payload) && err == nil {
				err = io.ErrShortWrite
			}
			writer.Close()
			done <- err
		}()
		var got bytes.Buffer
		for {
			chunk, err := reader.ReadMultiBufferTimeout(2 * time.Second)
			if err == io.EOF {
				break
			}
			if err != nil || chunk.Len() <= 0 || chunk.Len() > limit {
				reader.Interrupt()
				t.Fatalf("limit %d: got %d bytes, err %v", limit, chunk.Len(), err)
			}
			for _, b := range chunk {
				got.Write(b.Bytes())
			}
			buf.ReleaseMulti(chunk)
		}
		if err := <-done; err != nil || !bytes.Equal(got.Bytes(), payload) {
			t.Fatalf("limit %d: incorrect upload, err %v", limit, err)
		}
	}
}

func TestXHTTPInvalidPostRangeFailsBeforeOpeningStream(t *testing.T) {
	for _, limit := range []badoption.Range{{From: -1, To: 1}, {From: 0, To: 4096}, {From: 2, To: 1}} {
		client := Client{options: &option.V2RayXHTTPOptions{Mode: "packet-up"}}
		client.options.ScMaxEachPostBytes = &limit
		if _, err := client.DialContext(context.Background()); err == nil {
			t.Fatalf("accepted invalid POST limit %+v", limit)
		}
	}
}
