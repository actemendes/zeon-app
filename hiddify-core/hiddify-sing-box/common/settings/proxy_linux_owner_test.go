//go:build linux && !android

package settings

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	M "github.com/sagernet/sing/common/metadata"
)

// fakeGSettings keeps the schema state in plain files, so the test never
// touches the proxy of the desktop session that runs it.
func fakeGSettings(t *testing.T) (state string) {
	t.Helper()
	directory := t.TempDir()
	state = filepath.Join(directory, "state")
	if err := os.Mkdir(state, 0o700); err != nil {
		t.Fatal(err)
	}
	script := "#!/bin/sh\nf=\"" + state + "/$2.$3\"\nif [ \"$1\" = set ]; then echo \"$4\" > \"$f\"; else cat \"$f\"; fi\n"
	if err := os.WriteFile(filepath.Join(directory, "gsettings"), []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", directory+":/bin:/usr/bin")
	OwnershipPath = filepath.Join(directory, "owner")
	t.Cleanup(func() { OwnershipPath = "" })
	return state
}

func proxyMode(t *testing.T, state string) string {
	t.Helper()
	content, err := os.ReadFile(filepath.Join(state, "org.gnome.system.proxy.mode"))
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSpace(string(content))
}

func enableTestProxy(t *testing.T) *LinuxSystemProxy {
	t.Helper()
	if os.Getuid() == 0 {
		t.Skip("the system proxy belongs to a desktop user")
	}
	proxy, err := NewSystemProxy(context.Background(), M.ParseSocksaddrHostPort("127.0.0.1", 12334), true)
	if err != nil {
		t.Fatal(err)
	}
	if err := proxy.Enable(); err != nil {
		t.Fatal(err)
	}
	return proxy
}

func TestCleanDisableReleasesOwnership(t *testing.T) {
	state := fakeGSettings(t)
	proxy := enableTestProxy(t)
	if err := proxy.Disable(); err != nil {
		t.Fatal(err)
	}
	if proxyMode(t, state) != "none" {
		t.Fatal("proxy still enabled")
	}
	if _, err := os.Stat(OwnershipPath); !os.IsNotExist(err) {
		t.Fatal("ownership survived a clean stop")
	}
}

func TestRecoveryDisablesAbandonedProxy(t *testing.T) {
	state := fakeGSettings(t)
	enableTestProxy(t)
	if err := RecoverOwnedSystemProxy(); err != nil {
		t.Fatal(err)
	}
	if proxyMode(t, state) != "none" {
		t.Fatal("abandoned proxy was not disabled")
	}
}

func TestRecoveryPreservesUserProxy(t *testing.T) {
	state := fakeGSettings(t)
	enableTestProxy(t)
	path := filepath.Join(state, "org.gnome.system.proxy.http.port")
	if err := os.WriteFile(path, []byte("3128\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := RecoverOwnedSystemProxy(); err != nil {
		t.Fatal(err)
	}
	if proxyMode(t, state) != "manual" {
		t.Fatal("user proxy was disabled")
	}
	if _, err := os.Stat(OwnershipPath); !os.IsNotExist(err) {
		t.Fatal("stale ownership was kept")
	}
}
