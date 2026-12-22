//go:build linux && !android

// Command zeon-core hosts the ZEON core for the Linux desktop client.
//
// The Flutter process stays unprivileged. This process runs as the same user
// and receives only CAP_NET_ADMIN, CAP_NET_RAW and CAP_NET_BIND_SERVICE through
// file capabilities assigned by the package, so TUN works without root while
// the system proxy, files and session bus still belong to the user.
//
// The owner holds the write end of stdin. EOF means the owner is gone, for any
// reason including SIGKILL, and the core must release TUN, routes and proxy.
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"

	"github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/hiddify/hiddify-core/v2/hutils"
	"github.com/sagernet/sing-box/common/settings"
)

var (
	buildRevision      = "unknown"
	hiddifyCoreTree    = "unknown"
	hiddifySingBoxTree = "unknown"
	coreBuildTags      = "unknown"
	upstreamVersion    = "unknown"
)

const shutdownTimeout = 12 * time.Second

type event struct {
	Event    string            `json:"event"`
	Message  string            `json:"message,omitempty"`
	PID      int               `json:"pid,omitempty"`
	TUN      bool              `json:"tun"`
	Metadata map[string]string `json:"metadata,omitempty"`
}

func metadata() map[string]string {
	return map[string]string{
		"build_revision":        buildRevision,
		"hiddify_core_tree":     hiddifyCoreTree,
		"hiddify_sing_box_tree": hiddifySingBoxTree,
		"build_tags":            coreBuildTags,
		"upstream_version":      upstreamVersion,
		"go":                    runtime.Version(),
	}
}

func emit(out io.Writer, value event) {
	encoded, err := json.Marshal(value)
	if err != nil {
		return
	}
	fmt.Fprintf(out, "%s\n", encoded)
}

type hostOptions struct {
	base, working, temp, socket string
	debug                       bool
}

func parseOptions(args []string) (hostOptions, bool, error) {
	var options hostOptions
	var version bool
	flags := flag.NewFlagSet("zeon-core", flag.ContinueOnError)
	flags.StringVar(&options.base, "base", "", "base data directory")
	flags.StringVar(&options.working, "working", "", "working directory")
	flags.StringVar(&options.temp, "temp", "", "temporary directory")
	flags.StringVar(&options.socket, "socket", "", "management socket path")
	flags.BoolVar(&options.debug, "debug", false, "enable debug logging")
	flags.BoolVar(&version, "version", false, "print build metadata and exit")
	if err := flags.Parse(args); err != nil {
		return options, false, err
	}
	if version {
		return options, true, nil
	}
	for name, value := range map[string]string{
		"base": options.base, "working": options.working, "temp": options.temp, "socket": options.socket,
	} {
		if !filepath.IsAbs(value) {
			return options, false, fmt.Errorf("--%s must be an absolute path", name)
		}
	}
	return options, false, nil
}

func run() int {
	options, version, err := parseOptions(os.Args[1:])
	if err != nil {
		if !errors.Is(err, flag.ErrHelp) {
			emit(os.Stdout, event{Event: "error", Message: err.Error()})
		}
		return 2
	}
	if version {
		emit(os.Stdout, event{Event: "version", TUN: hutils.TunAllowed(), Metadata: metadata()})
		return 0
	}

	// A dead owner also closes stdout. Without a handler the first log line
	// after that would kill this process before it released TUN and the proxy.
	signal.Notify(make(chan os.Signal, 1), syscall.SIGPIPE)
	stop := make(chan os.Signal, 2)
	signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)
	ownerGone := make(chan struct{})
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		close(ownerGone)
	}()

	// Profiles and logs contain credentials: never create them world-readable.
	syscall.Umask(0o077)
	if err := os.MkdirAll(filepath.Join(options.working, "data"), 0o700); err != nil {
		emit(os.Stdout, event{Event: "error", Message: err.Error()})
		return 1
	}
	settings.OwnershipPath = filepath.Join(options.working, "data", "system-proxy.owner")
	if err := settings.RecoverOwnedSystemProxy(); err != nil {
		fmt.Fprintln(os.Stderr, "recover system proxy:", err)
	}

	mode := hcore.SetupMode_GRPC_NORMAL_INSECURE
	err = hcore.Setup(&hcore.SetupRequest{
		BasePath:   options.base,
		WorkingDir: options.working,
		TempDir:    options.temp,
		Listen:     hcore.UnixListenPrefix + options.socket,
		Debug:      options.debug,
		Mode:       mode,
	}, nil)
	if err != nil {
		emit(os.Stdout, event{Event: "error", Message: strings.TrimSpace(err.Error())})
		return 1
	}
	defer os.Remove(options.socket)
	emit(os.Stdout, event{Event: "ready", PID: os.Getpid(), TUN: hutils.TunAllowed(), Metadata: metadata()})

	select {
	case <-stop:
	case <-ownerGone:
	}

	closed := make(chan struct{})
	go func() {
		_ = hcore.Close(mode)
		close(closed)
	}()
	select {
	case <-closed:
		return 0
	case <-stop:
	case <-time.After(shutdownTimeout):
	}
	// The kernel removes TUN and its routes with the process. The proxy is a
	// persistent user setting and needs an explicit release.
	_ = settings.RecoverOwnedSystemProxy()
	return 1
}

func main() {
	os.Exit(run())
}
