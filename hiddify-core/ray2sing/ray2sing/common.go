package ray2sing

//based on https://github.com/XTLS/Xray-core/issues/91
//todo merge with https://github.com/XTLS/libXray/
import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strconv"

	"strings"
	"time"

	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing-box/option"
	T "github.com/sagernet/sing-box/option"
	E "github.com/sagernet/sing/common/exceptions"
	"github.com/sagernet/sing/common/json/badoption"
	"golang.org/x/net/http/httpguts"
)

const USER_AGENT string = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/127.0.0.0 Safari/537.36"

type ParserFunc func(string) (*option.Outbound, error)
type EndpointParserFunc func(string) (*T.Endpoint, error)

func getTLSOptions(decoded map[string]string) T.OutboundTLSOptionsContainer {
	if !(decoded["tls"] == "tls" || decoded["security"] == "tls" || decoded["security"] == "reality") {
		return T.OutboundTLSOptionsContainer{TLS: nil}
	}

	serverName := decoded["sni"]
	if serverName == "" {
		serverName = decoded["add"]
	}

	var ECHOpts *option.OutboundECHOptions
	valECH, hasECH := decoded["ech"]
	if hasECH {
		ECHOpts = &option.OutboundECHOptions{
			Enabled: true,
		}
		if len(valECH) > 5 {
			if !strings.Contains(valECH, "-----BEGIN ECH CONFIGS-----") {
				valECH = "-----BEGIN ECH CONFIGS-----\n" + valECH + "\n-----END ECH CONFIGS-----"
			}
			ECHOpts.Config = badoption.Listable[string]{valECH}
		}
	}

	fp := decoded["fp"]
	if fp == "" && decoded["security"] == "reality" {
		fp = "chrome"
	}
	insecure, err := getOneOf(decoded, "insecure", "allowinsecure")
	if err != nil {
		insecure = "false"
	}
	tlsOptions := &option.OutboundTLSOptions{
		Enabled:    true,
		ServerName: serverName,
		Insecure:   insecure == "true" || insecure == "1",
		DisableSNI: getOneOfN(decoded, "", "nosni") != "",
		ECH:        ECHOpts,
		// TLSTricks:  getTricksOptions(decoded),
	}
	if fp != "" && !tlsOptions.DisableSNI {
		tlsOptions.UTLS = &option.OutboundUTLSOptions{
			Enabled:     true,
			Fingerprint: fp,
		}
	}
	// REALITY is a TLS transport. Xray also uses it with Trojan.
	if decoded["security"] == "reality" {
		tlsOptions.Reality = &option.OutboundRealityOptions{
			Enabled:   true,
			PublicKey: decoded["pbk"],
			ShortID:   decoded["sid"],
		}
	}

	if alpn, ok := decoded["alpn"]; ok && alpn != "" {
		// getTransportOptions already fixes the protocol for WS, HTTPUpgrade
		// and gRPC. Advertising h2 for a WS upgrade breaks some front ends.
		tlsOptions.ALPN = strings.Split(alpn, ",")
		if getALPNversion(tlsOptions.ALPN) == 3 && isXHTTP(getOneOfN(decoded, "", "net", "type")) {
			tlsOptions.UTLS = nil
		}

	}
	return T.OutboundTLSOptionsContainer{
		TLS: tlsOptions,
	}

}

func getTricksOptions(decoded map[string]string) *option.TLSTricksOptions {
	trick := option.TLSTricksOptions{}
	if decoded["mc"] == "1" {
		trick.MixedCaseSNI = true
	}
	trick.PaddingMode = decoded["padmode"]
	trick.PaddingSNI = decoded["padsni"]
	trick.PaddingSize = decoded["padsize"]

	if !trick.MixedCaseSNI && trick.PaddingMode == "" && trick.PaddingSNI == "" && trick.PaddingSize == "" {
		return nil
	}
	return &trick
}
func getFragmentOptions(decoded map[string]string) option.TLSFragmentOptions {
	trick := option.TLSFragmentOptions{}
	fragment := decoded["fragment"]
	if fragment != "" {
		splt := strings.Split(fragment, ",")
		if len(splt) > 2 {
			if splt[0] == "tlshello" {
				trick.Size = splt[1]
				trick.Sleep = splt[2]
			} else {
				trick.Size = splt[0]
				trick.Sleep = splt[1]
			}
		}
	} else {
		trick.Size = decoded["fgsize"]
		trick.Sleep = decoded["fgsleep"]
	}
	if trick.Size != "" {
		trick.Enabled = true
	} else {
		trick.Enabled = false
	}

	return trick
}
func getMuxOptions(decoded map[string]string) *option.OutboundMultiplexOptions {
	mux := option.OutboundMultiplexOptions{}
	mux.Protocol = decoded["muxtype"]
	if mux.Protocol == "" {
		return nil
	}
	mux.Enabled = true
	mux.MaxConnections = toInt(decoded["muxmaxc"])
	// mux.MinStreams = toInt(decoded["muxsmin"])
	mux.MaxStreams = toInt(decoded["muxsmax"])
	mux.MinStreams = toInt(decoded["mux"])
	mux.Padding = decoded["muxpad"] == "true"

	if decoded["muxup"] != "" && decoded["muxdown"] != "" {
		mux.Brutal = &option.BrutalOptions{
			Enabled:  true,
			UpMbps:   toInt(decoded["muxup"]),
			DownMbps: toInt(decoded["muxdown"]),
		}
	}
	return &mux
}

// Carry additional upgrade headers through the URI bridge as one JSON
// object. Headers for the handshake itself belong to the transport.
func upgradeHeaders(raw string) (badoption.HTTPHeader, error) {
	if raw == "" {
		return nil, nil
	}
	var fields map[string]string
	if err := json.Unmarshal([]byte(raw), &fields); err != nil || fields == nil {
		return nil, fmt.Errorf("invalid upgrade headers")
	}
	headers := make(badoption.HTTPHeader, len(fields))
	for key, value := range fields {
		key = http.CanonicalHeaderKey(key)
		if !httpguts.ValidHeaderFieldName(key) || !httpguts.ValidHeaderFieldValue(value) || headers[key] != nil {
			return nil, fmt.Errorf("invalid or duplicate upgrade header")
		}
		switch key {
		case "Host", "Connection", "Upgrade", "Transfer-Encoding", "Content-Length", "Sec-Websocket-Key", "Sec-Websocket-Version":
			return nil, fmt.Errorf("reserved upgrade header")
		}
		headers[key] = badoption.Listable[string]{value}
	}
	return headers, nil
}

func getTransportOptions(decoded map[string]string) (*option.V2RayTransportOptions, error) {
	var transportOptions option.V2RayTransportOptions
	host, net, path := decoded["host"], decoded["net"], decoded["path"]
	if net == "" {
		net = decoded["type"]
	}
	if path == "" {
		path = decoded["servicename"]
	}
	if net == "raw" || net == "" {
		net = "tcp"
	}
	// fmoption.Printf("\n\nheaderType:%s, net:%s, type:%s\n\n", decoded["headerType"], net, decoded["type"])
	if (decoded["type"] == "http" || decoded["headertype"] == "http") && net == "tcp" {
		net = "http"
	}

	headers, err := upgradeHeaders(decoded["headers"])
	if err != nil {
		return nil, err
	}
	if headers != nil && net != "ws" && net != "httpupgrade" {
		return nil, fmt.Errorf("unexpected upgrade headers")
	}
	switch net {
	case "tcp":
		return nil, nil
	case "http":
		transportOptions.Type = C.V2RayTransportTypeHTTP
		if decoded["security"] != "tls" {
			transportOptions.HTTPOptions.Method = "GET"
		}
		if host != "" {
			transportOptions.HTTPOptions.Host = badoption.Listable[string]{host}
		}
		httpPath := path
		if httpPath == "" {
			httpPath = "/"
		}
		transportOptions.HTTPOptions.Path = httpPath
	case "httpupgrade":
		decoded["alpn"] = "http/1.1"
		transportOptions.Type = C.V2RayTransportTypeHTTPUpgrade
		transportOptions.HTTPUpgradeOptions.Host = host
		transportOptions.HTTPUpgradeOptions.Headers = headers
		if path != "" {
			if !strings.HasPrefix(path, "/") {
				path = "/" + path
			}
			pathURL, err := url.Parse(path)
			if err != nil {
				return &option.V2RayTransportOptions{}, err
			}
			// pathQuery := pathURL.Query()
			// transportOptions.HTTPUpgradeOptions.MaxEarlyData = 0
			// transportOptions.HTTPUpgradeOptions.EarlyDataHeaderName = "Sec-WebSocket-Protocol"
			// maxEarlyDataString := pathQuery.Get("ed")
			// if maxEarlyDataString != "" {
			// 	maxEarlyDate, err := strconv.ParseUint(maxEarlyDataString, 10, 32)
			// 	if err == nil {
			// 		// transportOptions.HTTPUpgradeOptions.MaxEarlyData = uint32(maxEarlyDate)
			// 		pathQuery.Del("ed")
			// 		pathURL.RawQuery = pathQuery.Encode()
			// 	}
			// }
			transportOptions.HTTPUpgradeOptions.Path = pathURL.String()
		}
	case "ws":
		decoded["alpn"] = "http/1.1"

		transportOptions.Type = C.V2RayTransportTypeWebsocket
		if host != "" {
			if headers == nil {
				headers = make(badoption.HTTPHeader)
			}
			headers["Host"] = badoption.Listable[string]{host}
		}
		transportOptions.WebsocketOptions.Headers = headers
		if path != "" {
			if !strings.HasPrefix(path, "/") {
				path = "/" + path
			}
			pathURL, err := url.Parse(path)
			if err != nil {
				return &option.V2RayTransportOptions{}, err
			}
			pathQuery := pathURL.Query()
			transportOptions.WebsocketOptions.MaxEarlyData = 0
			transportOptions.WebsocketOptions.EarlyDataHeaderName = "Sec-WebSocket-Protocol"
			maxEarlyDataString := pathQuery.Get("ed")
			if maxEarlyDataString != "" {
				maxEarlyDate, err := strconv.ParseUint(maxEarlyDataString, 10, 32)
				if err == nil {
					transportOptions.WebsocketOptions.MaxEarlyData = uint32(maxEarlyDate)
					pathQuery.Del("ed")
					pathURL.RawQuery = pathQuery.Encode()
				}
			}
			transportOptions.WebsocketOptions.Path = pathURL.String()
		}
	case "grpc":
		decoded["alpn"] = "h2"
		transportOptions.Type = C.V2RayTransportTypeGRPC
		transportOptions.GRPCOptions = option.V2RayGRPCOptions{
			ServiceName:         path,
			Authority:           decoded["authority"],
			IdleTimeout:         badoption.Duration(15 * time.Second),
			PingTimeout:         badoption.Duration(15 * time.Second),
			PermitWithoutStream: false,
		}
	case "quic":
		decoded["alpn"] = "h3"
		transportOptions.Type = C.V2RayTransportTypeQUIC

	case "xhttp", "splithttp":
		transportOptions.Type = C.V2RayTransportTypeXHTTP
		switch decoded["mode"] {
		case "", "auto", "stream-one", "stream-up", "packet-up":
		default:
			return nil, errXHTTP
		}
		transportOptions.XHTTPOptions = option.V2RayXHTTPOptions{
			Mode: getOneOfN(decoded, "auto", "mode"),
			V2RayXHTTPBaseOptions: option.V2RayXHTTPBaseOptions{
				Host: host,
				Path: path,
			},
		}

		if extra, ok := decoded["extra"]; ok {
			if err := applyXHTTPExtra(&transportOptions.XHTTPOptions, extra); err != nil {
				return nil, err
			}
		}

	default:
		return nil, E.New("unknown transport type: " + net)
	}

	return &transportOptions, nil
}
func getALPNversion(s []string) int {
	if len(s) == 0 {
		return 1
	}
	if s[0] == "h3" {
		return 3
	}
	if s[0] == "h2" {
		return 2
	}
	return 1
}

func getDialerOptions(decoded map[string]string) option.DialerOptions {
	fragment := getFragmentOptions(decoded)
	return T.DialerOptions{
		// TCPFastOpen: !fragment.Enabled,
		TLSFragment: fragment,
	}
}

func decodeBase64IfNeeded(b64string string) (string, error) {

	decodedBytes, err := decodeBase64FaultTolerant(b64string)

	if err != nil {
		return b64string, err
	}

	return string(decodedBytes), nil
}

func toInt(s string) int {
	i, _ := strconv.Atoi(s)
	return i
}

func toUInt16(s string, defaultPort uint16) uint16 {
	val, err := strconv.ParseInt(s, 10, 17)
	if err != nil {
		// fmoption.Printf("err %v", err)
		// handle the error appropriately; here we return 0
		return defaultPort
	}
	return uint16(val)
}

func toInt16(s string, defaultPort int16) int16 {
	val, err := strconv.ParseInt(s, 10, 17)
	if err != nil {
		// fmoption.Printf("err %v", err)
		// handle the error appropriately; here we return 0
		return defaultPort
	}
	return int16(val)
}

func isIPOnly(s string) bool {
	return net.ParseIP(s) != nil
}

func getOneOf(dic map[string]string, headers ...string) (string, error) {
	for _, h := range headers {
		if str, ok := dic[h]; ok {
			return str, nil
		}
	}
	return "", fmt.Errorf("not found")
}

func getOneOfN(dic map[string]string, defaultval string, headers ...string) string {
	for _, h := range headers {
		if str, ok := dic[h]; ok {
			return str
		}
	}
	return defaultval
}
