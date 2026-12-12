package tls

import (
	"crypto/sha256"
	"crypto/subtle"
	"crypto/x509"
	"errors"
	"time"

	"github.com/sagernet/sing-box/option"
)

// Xray pinnedPeerCertSha256 authenticates an exact leaf directly. If only a CA
// matches, the leaf must also verify for this server against that CA alone.
func peerCertificateVerifier(options option.OutboundTLSOptions, serverName string, now func() time.Time) (func([]*x509.Certificate) error, error) {
	if !options.Enabled || options.PinnedPeerCertSHA256 == nil || options.Insecure ||
		options.Reality != nil || len(options.CertificatePublicKeySHA256) != 0 ||
		len(options.Certificate) != 0 || options.CertificatePath != "" {
		return nil, errors.New("incompatible peer certificate pin settings")
	}
	pin, err := option.ParsePeerCertSHA256(*options.PinnedPeerCertSHA256)
	if err != nil {
		return nil, err
	}
	return func(certs []*x509.Certificate) error {
		for i, cert := range certs {
			if cert == nil || len(cert.Raw) == 0 {
				return errors.New("invalid peer certificate")
			}
			digest := sha256.Sum256(cert.Raw)
			if subtle.ConstantTimeCompare(digest[:], pin[:]) != 1 {
				continue
			}
			if i == 0 {
				return nil
			}
			if !cert.IsCA || serverName == "" {
				return errors.New("invalid pinned CA or missing server name")
			}
			verify := x509.VerifyOptions{
				DNSName:       serverName,
				Roots:         x509.NewCertPool(),
				Intermediates: x509.NewCertPool(),
			}
			verify.Roots.AddCert(cert)
			if now != nil {
				verify.CurrentTime = now()
			}
			for _, intermediate := range certs[1:] {
				if intermediate != nil {
					verify.Intermediates.AddCert(intermediate)
				}
			}
			_, err := certs[0].Verify(verify)
			return err
		}
		return errors.New("peer certificate SHA-256 mismatch")
	}, nil
}
