package ray2sing

import (
	"encoding/json"
	"fmt"
	"strconv"
	"strings"

	T "github.com/sagernet/sing-box/option"
)

func decodeVmess(vmessConfig string) (map[string]string, error) {
	vmessData := vmessConfig[8:]
	decodedData, err := decodeBase64FaultTolerant(vmessData)
	if err != nil {
		return nil, err
	}
	var data map[string]interface{}
	err = json.Unmarshal([]byte(decodedData), &data)
	if err != nil {
		return nil, err
	}
	// Query-based protocols already normalize keys in ParseUrl. Apply the
	// same convention to VMess JSON without lowercasing values or headers.
	fields := make(map[string]string, len(data))
	for key, value := range data {
		key = strings.ReplaceAll(strings.ToLower(key), "_", "")
		if _, duplicate := fields[key]; duplicate {
			return nil, fmt.Errorf("duplicate VMess option")
		}
		switch v := value.(type) {
		case string:
			fields[key] = v
		case float64:
			fields[key] = strconv.Itoa(int(v))
		case map[string]interface{}:
			raw, err := json.Marshal(v)
			if err != nil {
				return nil, err
			}
			fields[key] = string(raw)
		default:
			fields[key] = fmt.Sprintf("%v", v)
		}
	}
	if fields["security"] == "" && (fields["tls"] == "reality" || fields["tls"] == "tls") {
		fields["security"] = fields["tls"]
	}
	return fields, nil
}

func VmessSingbox(vmessURL string) (*T.Outbound, error) {
	decoded, err := decodeVmess(vmessURL)
	if err != nil {
		return nil, err
	}

	port := toUInt16(decoded["port"], 443)
	transportOptions, err := getTransportOptions(decoded)
	if err != nil {
		return nil, err
	}
	security := "auto"
	if decoded["scy"] != "" {
		security = decoded["scy"]
	}
	packetEncoding := decoded["packetencoding"]
	if packetEncoding == "" {
		packetEncoding = "xudp"
	}
	return &T.Outbound{
		Tag:  decoded["ps"],
		Type: "vmess",
		Options: &T.VMessOutboundOptions{
			DialerOptions: getDialerOptions(decoded),
			ServerOptions: T.ServerOptions{
				Server:     decoded["add"],
				ServerPort: port,
			},
			UUID:                        decoded["id"],
			Security:                    security,
			AlterId:                     toInt(decoded["aid"]),
			GlobalPadding:               false,
			AuthenticatedLength:         true,
			PacketEncoding:              packetEncoding,
			OutboundTLSOptionsContainer: getTLSOptions(decoded),
			Transport:                   transportOptions,
			Multiplex:                   getMuxOptions(decoded),
		},
	}, nil
}
