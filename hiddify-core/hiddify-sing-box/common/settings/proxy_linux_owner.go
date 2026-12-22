//go:build linux && !android

package settings

import (
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"strconv"
	"strings"

	"github.com/sagernet/sing/common"
	M "github.com/sagernet/sing/common/metadata"
)

// OwnershipPath enables crash recovery of the desktop proxy. While the proxy
// is enabled the file records its address, so the next start can tell a proxy
// left behind by a killed core from one the user configured afterwards.
var OwnershipPath string

type proxyOwnership struct {
	Host string `json:"host"`
	Port uint16 `json:"port"`
}

func (p *LinuxSystemProxy) claim() error {
	if OwnershipPath == "" {
		return nil
	}
	content, err := json.Marshal(proxyOwnership{Host: p.serverAddr.AddrString(), Port: p.serverAddr.Port})
	if err != nil {
		return err
	}
	return os.WriteFile(OwnershipPath, content, 0o600)
}

func (p *LinuxSystemProxy) release() {
	if OwnershipPath != "" {
		_ = os.Remove(OwnershipPath)
	}
}

// RecoverOwnedSystemProxy disables a proxy left by a core that did not exit
// cleanly. A proxy changed by the user since then is preserved.
func RecoverOwnedSystemProxy() error {
	if OwnershipPath == "" {
		return nil
	}
	content, err := os.ReadFile(OwnershipPath)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var owned proxyOwnership
	if json.Unmarshal(content, &owned) != nil || owned.Port == 0 {
		return os.Remove(OwnershipPath)
	}
	proxy := &LinuxSystemProxy{serverAddr: M.ParseSocksaddrHostPort(owned.Host, owned.Port)}
	proxy.hasGSettings = common.Error(exec.LookPath("gsettings")) == nil && gnomeProxyMatches(owned)
	for writer, reader := range map[string]string{"kwriteconfig5": "kreadconfig5", "kwriteconfig6": "kreadconfig6"} {
		if common.Error(exec.LookPath(writer)) == nil && kdeProxyMatches(reader, owned) {
			proxy.kWriteConfigCmd = writer
		}
	}
	if err := proxy.Disable(); err != nil {
		return err
	}
	proxy.release()
	return nil
}

func gnomeProxyMatches(owned proxyOwnership) bool {
	mode := readSetting("gsettings", "get", "org.gnome.system.proxy", "mode")
	host := readSetting("gsettings", "get", "org.gnome.system.proxy.http", "host")
	port := readSetting("gsettings", "get", "org.gnome.system.proxy.http", "port")
	return mode == "manual" && host == owned.Host && port == strconv.Itoa(int(owned.Port))
}

func kdeProxyMatches(reader string, owned proxyOwnership) bool {
	kind := readSetting(reader, "--file", "kioslaverc", "--group", "Proxy Settings", "--key", "ProxyType")
	address := readSetting(reader, "--file", "kioslaverc", "--group", "Proxy Settings", "--key", "httpProxy")
	return kind == "1" && address == "http://"+M.ParseSocksaddrHostPort(owned.Host, owned.Port).String()
}

func readSetting(name string, args ...string) string {
	output, err := exec.Command(name, args...).Output()
	if err != nil {
		return ""
	}
	return strings.Trim(strings.TrimSpace(string(output)), "'")
}
