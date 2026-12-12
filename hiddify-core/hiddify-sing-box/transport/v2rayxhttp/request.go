package xhttp

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/sagernet/sing-box/common/xray/buf"
	"github.com/sagernet/sing-box/option"
	"golang.org/x/net/http/httpguts"
	"golang.org/x/net/http2/hpack"
)

// Request metadata belongs to a single exchange. The transport and its
// options are shared by parallel streams.
func setField(req *http.Request, place, key, value string) error {
	switch place {
	case "path", "":
		req.URL.Path = strings.TrimSuffix(req.URL.Path, "/") + "/" + value
		req.URL.RawPath = ""
	case "query":
		q := req.URL.Query()
		q.Set(key, value)
		req.URL.RawQuery = q.Encode()
	case "header":
		if !httpguts.ValidHeaderFieldName(key) {
			return errors.New("invalid XHTTP header name")
		}
		req.Header.Set(key, value)
	case "cookie":
		cookie := &http.Cookie{Name: key, Value: value}
		if err := cookie.Valid(); err != nil {
			return errors.New("invalid XHTTP cookie")
		}
		req.AddCookie(cookie)
	default:
		return errors.New("unsupported XHTTP metadata placement")
	}
	return nil
}

func metaKey(place, key, label string) string {
	if key != "" {
		return key
	}
	if place == "header" {
		return "X-" + label
	}
	return "x_" + strings.ToLower(label)
}

func applyMetadata(req *http.Request, o *option.V2RayXHTTPBaseOptions, session, seq string) error {
	if err := applyPadding(req, o); err != nil {
		return err
	}
	if session != "" {
		if err := setField(req, o.SessionIDPlacement, metaKey(o.SessionIDPlacement, o.SessionIDKey, "Session"), session); err != nil {
			return err
		}
	}
	if seq != "" {
		return setField(req, o.SeqPlacement, metaKey(o.SeqPlacement, o.SeqKey, "Seq"), seq)
	}
	return nil
}

func applyPadding(req *http.Request, o *option.V2RayXHTTPBaseOptions) error {
	length := int(o.GetNormalizedXPaddingBytes().Rand())
	if length < 0 || length > http.DefaultMaxHeaderBytes {
		return errors.New("invalid XHTTP padding length")
	}
	placement, key, header := "queryInHeader", "x_padding", "Referer"
	value := strings.Repeat("X", length)
	if o.XPaddingObfsMode {
		if o.XPaddingPlacement != "" {
			placement = o.XPaddingPlacement
		}
		if o.XPaddingKey != "" {
			key = o.XPaddingKey
		}
		if o.XPaddingHeader != "" {
			header = o.XPaddingHeader
		}
		if o.XPaddingMethod == "tokenish" {
			// Match the requested size after HTTP/2 header compression.
			data := make([]byte, length)
			if _, err := rand.Read(data); err != nil {
				return err
			}
			const symbols = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
			for i, b := range data {
				data[i] = symbols[int(b)%len(symbols)]
			}
			value = string(data)
			if extra := length - int(hpack.HuffmanEncodeLength(value)); extra > 0 {
				value += strings.Repeat("X", extra)
			}
		}
	}
	switch placement {
	case "queryInHeader":
		u := *req.URL
		u.RawQuery = url.Values{key: {value}}.Encode()
		return setField(req, "header", header, u.String())
	case "header":
		return setField(req, "header", header, value)
	case "cookie", "query":
		return setField(req, placement, key, value)
	default:
		return errors.New("unsupported XHTTP padding placement")
	}
}

func packetRequest(ctx context.Context, o *option.V2RayXHTTPBaseOptions, endpoint, session, seq string, packet buf.MultiBuffer) (*http.Request, error) {
	defer buf.ReleaseMulti(packet)
	method := strings.ToUpper(o.UplinkHTTPMethod)
	if method == "" {
		method = http.MethodPost
	}
	if method != http.MethodGet && method != http.MethodPost {
		return nil, errors.New("unsupported XHTTP packet method")
	}
	data := make([]byte, packet.Len())
	packet.Copy(data)
	var body *bytes.Reader
	var req *http.Request
	var err error
	switch o.UplinkDataPlacement {
	case "", "auto", "body":
		if method == http.MethodGet {
			return nil, errors.New("XHTTP GET requires a header or cookie payload")
		}
		body = bytes.NewReader(data)
		req, err = http.NewRequestWithContext(ctx, method, endpoint, body)
	case "header", "cookie":
		req, err = http.NewRequestWithContext(ctx, method, endpoint, nil)
	default:
		return nil, errors.New("unsupported XHTTP payload placement")
	}
	if err != nil {
		return nil, err
	}
	req.Header = o.GetRequestHeader()
	if body == nil {
		if o.UplinkDataKey == "" {
			return nil, errors.New("missing XHTTP payload key")
		}
		encoded := base64.RawURLEncoding.EncodeToString(data)
		join, size := "-", 3500
		if o.UplinkDataPlacement == "cookie" {
			join, size = "_", 2560
		}
		for i := 0; len(encoded) > 0; i++ {
			if chunk := o.UplinkChunkSize; chunk != nil && chunk.To != 0 {
				if chunk.From <= 0 || chunk.To < chunk.From {
					return nil, errors.New("invalid XHTTP chunk range")
				}
				size = max(64, int(chunk.Rand()))
			}
			end := min(size, len(encoded))
			if err := setField(req, o.UplinkDataPlacement, o.UplinkDataKey+join+strconv.Itoa(i), encoded[:end]); err != nil {
				return nil, err
			}
			encoded = encoded[end:]
		}
	}
	if err := applyMetadata(req, o, session, seq); err != nil {
		return nil, err
	}
	return req, nil
}
