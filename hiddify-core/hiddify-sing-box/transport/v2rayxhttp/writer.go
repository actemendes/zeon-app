package xhttp

import (
	"github.com/sagernet/sing-box/common/xray/buf"
	"github.com/sagernet/sing-box/common/xray/pipe"
)

type uploadWriter struct {
	*pipe.Writer
	chunkSize int
}

func newUploadPipe(maxUploadSize int32) (*pipe.Reader, uploadWriter) {
	// The pipe checks its size before accepting the next buffer. Reserve
	// room for one whole chunk, even when the POST limit is below buf.Size.
	chunkSize := min(maxUploadSize, buf.Size)
	reader, writer := pipe.New(pipe.WithSizeLimit(maxUploadSize - chunkSize))
	return reader, uploadWriter{writer, int(chunkSize)}
}

func (w uploadWriter) Write(b []byte) (int, error) {
	written := 0
	for len(b) > 0 {
		chunk := buf.New()
		n, err := chunk.Write(b[:min(len(b), w.chunkSize)])
		if err != nil {
			chunk.Release()
			return written, err
		}
		if err := w.WriteMultiBuffer(buf.MultiBuffer{chunk}); err != nil {
			return written, err
		}
		// The reader owns chunk now and may have already released it.
		written += n
		b = b[n:]
	}
	return written, nil
}
