package ray2sing

import (
	"bytes"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"strings"

	"github.com/sagernet/sing-box/option"
	"golang.org/x/net/http/httpguts"
)

type XHTTPExtra struct {
	option.V2RayXHTTPBaseOptions
	DownloadSettings *DownloadSettings `json:"downloadSettings,omitempty"`
}

type DownloadSettings struct {
	option.V2RayXHTTPBaseOptions
	Address           string             `json:"address"`
	Port              uint16             `json:"port"`
	Security          string             `json:"security"`
	Network           string             `json:"network"`
	TLSSettings       *TLSConfig         `json:"tlsSettings"`
	REALITYSettings   *REALITYConfig     `json:"realitySettings"`
	XHTTPSettings     *downloadTransport `json:"xhttpSettings"`
	SplitHTTPSettings *downloadTransport `json:"splithttpSettings"`
}

type downloadTransport struct {
	option.V2RayXHTTPBaseOptions
	Mode  string          `json:"mode"`
	Extra json.RawMessage `json:"extra"`
}

type TLSConfig struct {
	Insecure    bool     `json:"allowInsecure"`
	ServerName  string   `json:"serverName"`
	ALPN        []string `json:"alpn"`
	Fingerprint string   `json:"fingerprint"`
}

type REALITYConfig struct {
	Fingerprint string `json:"fingerprint"`
	ServerName  string `json:"serverName"`
	PublicKey   string `json:"publicKey"`
	ShortId     string `json:"shortId"`
}

var errXHTTP = errors.New("unsupported or invalid XHTTP settings")

func isXHTTP(network string) bool {
	return network == "xhttp" || network == "splithttp"
}

// Use a strict schema for both Xray JSON and direct links. Ignoring an
// unknown certificate restriction here can remove a trust requirement.
func decodeExtra(raw []byte, out any) error {
	if !bytes.HasPrefix(bytes.TrimSpace(raw), []byte("{")) {
		return errXHTTP
	}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(out); err != nil || decoder.Decode(new(any)) != io.EOF {
		return errXHTTP
	}
	return nil
}

func validXHTTPHeaders(headers map[string]string) bool {
	for k, v := range headers {
		if !httpguts.ValidHeaderFieldName(k) || !httpguts.ValidHeaderFieldValue(v) || strings.EqualFold(k, "Host") {
			return false
		}
	}
	return true
}

func applyXHTTPExtra(target *option.V2RayXHTTPOptions, raw string) error {
	var x XHTTPExtra
	if err := decodeExtra([]byte(raw), &x); err != nil || !validXHTTPHeaders(x.Headers) {
		return errXHTTP
	}
	if x.Host == "" {
		x.Host = target.Host
	}
	if x.Path == "" {
		x.Path = target.Path
	}
	target.V2RayXHTTPBaseOptions = x.V2RayXHTTPBaseOptions
	dl := x.DownloadSettings
	if dl == nil {
		return nil
	}
	if target.Mode == "stream-one" || dl.Address == "" || dl.Port == 0 || (dl.Network != "" && !isXHTTP(dl.Network)) {
		return errXHTTP
	}
	// Some providers send a flat transport in downloadSettings. Xray writes
	// it inside xhttpSettings / splithttpSettings, with an optional extra.
	nested := dl.XHTTPSettings
	if dl.SplitHTTPSettings != nil {
		if nested != nil {
			return errXHTTP
		}
		nested = dl.SplitHTTPSettings
	}
	if nested != nil {
		if nested.Mode != "" && nested.Mode != "auto" && nested.Mode != target.Mode {
			return errXHTTP
		}
		if len(nested.Extra) > 0 && string(nested.Extra) != "null" {
			if err := decodeExtra(nested.Extra, &nested.V2RayXHTTPBaseOptions); err != nil {
				return err
			}
		}
		// Keep flat base fields that the nested object did not override.
		// The options type omits zero values and canonicalizes ranges.
		overlay, err := json.Marshal(nested.V2RayXHTTPBaseOptions)
		if err != nil || json.Unmarshal(overlay, &dl.V2RayXHTTPBaseOptions) != nil {
			return errXHTTP
		}
	}
	if dl.Path == "" {
		dl.Path = target.Path
	}
	if !validXHTTPHeaders(dl.Headers) {
		return errXHTTP
	}
	down := &option.V2RayXHTTPDownloadOptions{
		V2RayXHTTPBaseOptions: dl.V2RayXHTTPBaseOptions,
		ServerOptions:         option.ServerOptions{Server: dl.Address, ServerPort: dl.Port},
	}
	switch dl.Security {
	case "", "none":
		if dl.TLSSettings != nil || dl.REALITYSettings != nil {
			return errXHTTP
		}
	case "tls":
		t := dl.TLSSettings
		if t == nil || dl.REALITYSettings != nil {
			return errXHTTP
		}
		down.TLS = &option.OutboundTLSOptions{
			Enabled: true, ALPN: t.ALPN, Insecure: t.Insecure, ServerName: t.ServerName,
		}
		if t.Fingerprint != "" && getALPNversion(t.ALPN) != 3 {
			down.TLS.UTLS = &option.OutboundUTLSOptions{Enabled: true, Fingerprint: t.Fingerprint}
		}
	case "reality":
		r := dl.REALITYSettings
		if r == nil || dl.TLSSettings != nil || r.Fingerprint == "" {
			return errXHTTP
		}
		key, err := base64.RawURLEncoding.DecodeString(r.PublicKey)
		if err != nil || len(key) != 32 || bytes.Equal(key, make([]byte, 32)) {
			return errXHTTP
		}
		if _, err := hex.DecodeString(r.ShortId); err != nil || len(r.ShortId) > 16 {
			return errXHTTP
		}
		down.TLS = &option.OutboundTLSOptions{
			Enabled:    true,
			Reality:    &option.OutboundRealityOptions{Enabled: true, PublicKey: r.PublicKey, ShortID: r.ShortId},
			UTLS:       &option.OutboundUTLSOptions{Enabled: true, Fingerprint: r.Fingerprint},
			ServerName: r.ServerName,
		}
	default:
		return errXHTTP
	}
	target.Download = down
	return nil
}
