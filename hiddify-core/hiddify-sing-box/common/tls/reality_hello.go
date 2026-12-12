//go:build with_utls

package tls

import (
	"net"
	"slices"

	utls "github.com/metacubex/utls"
)

// XTLS/REALITY 4bb46b2afd8b (tls.go) requires a hybrid key share before
// X25519. The latter remains the authentication key for older servers.
// Reference: hiddify/hiddify-sing-box a26e58b37698, common/tls/h_reality_hello.go.
// Prepare a fresh preset per connection so uTLS owns both private keys.
func newRealityClientHello(conn net.Conn, config *utls.Config, id utls.ClientHelloID) (*utls.UConn, error) {
	spec, err := utls.UTLSIdToSpec(id)
	if err != nil {
		if id.Client != utls.HelloRandomized.Client {
			return nil, err
		}
		// The randomized profile only exists after uTLS generates it. Keep
		// its extension choices but discard the probe's public key material.
		probe := utls.UClient(nil, config.Clone(), id)
		if err := probe.BuildHandshakeStateWithoutSession(); err != nil {
			return nil, err
		}
		spec.CipherSuites = probe.HandshakeState.Hello.CipherSuites
		spec.CompressionMethods = probe.HandshakeState.Hello.CompressionMethods
		spec.Extensions = probe.Extensions
	}

	// Older presets (including Android OkHttp) may lack TLS 1.3 entirely.
	if spec.TLSVersMax != 0 && spec.TLSVersMax < utls.VersionTLS13 {
		spec.TLSVersMax = utls.VersionTLS13
	}
	if !slices.Contains(spec.CipherSuites, utls.TLS_AES_128_GCM_SHA256) {
		spec.CipherSuites = append([]uint16{utls.TLS_AES_128_GCM_SHA256, utls.TLS_AES_256_GCM_SHA384, utls.TLS_CHACHA20_POLY1305_SHA256}, spec.CipherSuites...)
	}
	versions := realityExtension(&spec, &utls.SupportedVersionsExtension{Versions: []uint16{utls.VersionTLS12}})
	if !slices.Contains(versions.Versions, utls.VersionTLS13) {
		versions.Versions = append([]uint16{utls.VersionTLS13}, versions.Versions...)
	}
	realityExtension(&spec, &utls.PSKKeyExchangeModesExtension{Modes: []uint8{utls.PskModeDHE}})
	realityExtension(&spec, &utls.SignatureAlgorithmsExtension{SupportedSignatureAlgorithms: []utls.SignatureScheme{
		utls.ECDSAWithP256AndSHA256, utls.PSSWithSHA256, utls.PKCS1WithSHA256,
	}})
	// Apply the requested ALPN before serializing the authenticated bytes.
	if len(config.NextProtos) != 0 {
		realityExtension(&spec, &utls.ALPNExtension{}).AlpnProtocols = config.NextProtos
	}

	curves := realityExtension(&spec, &utls.SupportedCurvesExtension{})
	shares := realityExtension(&spec, &utls.KeyShareExtension{})
	ordered := []utls.CurveID{utls.X25519MLKEM768, utls.X25519}
	keys := []utls.KeyShare{{Group: utls.X25519MLKEM768}, {Group: utls.X25519}}
	for _, curve := range curves.Curves {
		switch {
		case realityGreaseGroup(curve):
			ordered = append([]utls.CurveID{curve}, ordered...)
		case !slices.Contains(ordered, curve):
			ordered = append(ordered, curve)
		}
	}
	for _, share := range shares.KeyShares {
		switch {
		case realityGreaseGroup(share.Group):
			keys = append([]utls.KeyShare{share}, keys...)
		case share.Group != utls.X25519 && share.Group != utls.X25519MLKEM768:
			keys = append(keys, utls.KeyShare{Group: share.Group})
		}
	}
	curves.Curves, shares.KeyShares = ordered, keys

	client := utls.UClient(conn, config, utls.HelloCustom)
	if err := client.ApplyPreset(&spec); err != nil {
		return nil, err
	}
	if err := client.BuildHandshakeState(); err != nil {
		return nil, err
	}
	return client, nil
}

func realityExtension[T utls.TLSExtension](spec *utls.ClientHelloSpec, fallback T) T {
	for _, ext := range spec.Extensions {
		if found, ok := ext.(T); ok {
			return found
		}
	}
	spec.Extensions = append(spec.Extensions, fallback)
	return fallback
}

func realityGreaseGroup(group utls.CurveID) bool {
	// RFC 8701 reserves 0x0a0a, 0x1a1a, ... 0xfafa.
	return byte(group>>8) == byte(group) && group&15 == 10
}
