package option

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strings"
)

// A peer certificate pin hashes the complete DER certificate, not the SPKI.
func ParsePeerCertSHA256(value string) ([sha256.Size]byte, error) {
	var pin [sha256.Size]byte
	invalid := errors.New("invalid SHA-256 peer certificate pin")
	if len(value) == sha256.Size*3-1 {
		for i := 2; i < len(value); i += 3 {
			if value[i] != ':' {
				return pin, invalid
			}
		}
		value = strings.ReplaceAll(value, ":", "")
	}
	if len(value) != hex.EncodedLen(len(pin)) {
		return pin, invalid
	}
	if _, err := hex.Decode(pin[:], []byte(value)); err != nil {
		return pin, invalid
	}
	return pin, nil
}
