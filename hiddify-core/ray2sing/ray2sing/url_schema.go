package ray2sing

import (
	"errors"
	"net/url"
	"regexp"
	"strings"

	T "github.com/sagernet/sing-box/option"
)

// HysteriaURLData holds the parsed data from a Hysteria URL.
type UrlSchema struct {
	Scheme      string
	Username    string
	Password    string
	Hostname    string
	Port        uint16
	Name        string
	Params      map[string]string
	peerCertPin *string
}

func (u UrlSchema) GetServerOption() T.ServerOptions {
	return T.ServerOptions{
		Server:     u.Hostname,
		ServerPort: u.Port,
	}
}

// func (u UrlSchema) GetRelayOptions() (*T.TurnRelayOptions, error) {
// 	return ParseTurnURL(u.Params["relay"])
// }

// parseHysteria2 parses a given URL and returns a HysteriaURLData struct.
func ParseUrl(inputURL string, defaultPort uint16) (*UrlSchema, error) {
	parsedURL, err := url.Parse(inputURL)
	if err != nil {
		return nil, err
	}
	port := toUInt16(parsedURL.Port(), defaultPort)

	data := &UrlSchema{
		Scheme:   parsedURL.Scheme,
		Username: parsedURL.User.Username(),
		Password: getPassword(parsedURL),
		Hostname: parsedURL.Hostname(),
		Port:     port,
		Name:     parsedURL.Fragment,
		Params:   make(map[string]string),
	}
	if isBase64CharsOnly(data.Username) {
		userInfo, err := decodeBase64IfNeeded(data.Username)

		// fmt.Print(userInfo)
		if err == nil && isValidChar(userInfo) {
			// If decoding is successful, use the decoded string
			userDetails := strings.Split(userInfo, ":")
			if len(userDetails) == 2 {
				data.Username = userDetails[0]
				data.Password = userDetails[1]
			}
		}
	}

	query, queryErr := url.ParseQuery(parsedURL.RawQuery)
	supportsPin := data.Scheme == "vless" || data.Scheme == "svless" || data.Scheme == "hy2" || data.Scheme == "hysteria2"
	if supportsPin && queryErr != nil {
		// URL.Query silently drops malformed values, including pin parameters.
		return nil, errors.New("malformed proxy URI query")
	}
	for key, values := range query {
		key = strings.ReplaceAll(strings.ToLower(key), "_", "")
		if supportsPin && (strings.HasPrefix(key, "pinnedpeer") || key == "pinsha256") {
			if (key != "pinnedpeercertsha256" && key != "pinsha256") || len(values) != 1 || data.peerCertPin != nil {
				return nil, errors.New("unsupported or duplicate certificate pin")
			}
			if _, err := T.ParsePeerCertSHA256(values[0]); err != nil {
				return nil, err
			}
			data.peerCertPin = &values[0]
		}
		data.Params[key] = strings.Join(values, ",")
	}

	return data, nil
}

func applyPeerCertPin(u *UrlSchema, tls *T.OutboundTLSOptions) error {
	if u.peerCertPin == nil {
		return nil
	}
	if tls == nil || !tls.Enabled || tls.Reality != nil {
		return errors.New("certificate pin requires TLS")
	}
	tls.Insecure = false
	tls.PinnedPeerCertSHA256 = u.peerCertPin
	return nil
}

func getPassword(u *url.URL) string {
	if password, ok := u.User.Password(); ok {
		return password
	}
	return ""
}

var base64CharRegex = regexp.MustCompile(`^[A-Za-z0-9+/=]+$`)

func isBase64CharsOnly(s string) bool {
	return base64CharRegex.MatchString(s)
}

var validCharRegex = regexp.MustCompile(`^[A-Za-z0-9+/=_)(: !~@#$%^&*-]+$`)

func isValidChar(s string) bool {

	return validCharRegex.MatchString(s)
}
