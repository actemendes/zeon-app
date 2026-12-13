package config

import (
	context "context"
	"encoding/base64"
	"fmt"
	"math/rand"
	"net"
	"net/netip"
	"net/url"
	"os"
	"slices"
	"sort"
	"strconv"
	"strings"
	sync "sync"
	"time"

	"github.com/hiddify/hiddify-core/v2/hutils"
	mDNS "github.com/miekg/dns"
	"github.com/sagernet/sing-box/common/urltest"
	C "github.com/sagernet/sing-box/constant"
	sdns "github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/common/json/badoption"
	"github.com/sagernet/wireguard-go/hiddify"
)

const (
	zeonBackendHealthURL = urltest.ZeonHealthURL

	DNSRemoteTag                  = "dns-remote"
	DNSRemoteTagFallback          = "dns-remote-fallback"
	DNSIPv6CapabilityBootstrapTag = "dns-ipv6-capability-bootstrap"
	DNSLocalTag                   = "dns-local"
	DNSStaticTag                  = "dns-static"
	DNSDirectTag                  = "dns-direct"
	DNSRemoteNoWarpTag            = "dns-remote-no-warp"
	// DNSBlockTag        = "dns-block"
	DNSFakeTag         = "dns-fake"
	DNSTricksDirectTag = "dns-trick-direct"
	// DNSMultiDirectTag  = "dns-multi-direct"
	// DNSMultiRemoteTag  = "dns-multi-remote"
	DNSMultiDirectTag = "dns-direct"
	DNSMultiRemoteTag = "dns-remote"

	OutboundDirectTag = "direct §hide§"
	OutboundBypassTag = "bypass §hide§"
	// OutboundBlockTag          = "block §hide§"
	OutboundSelectTag         = "select"
	OutboundURLTestTag        = "lowest"
	OutboundRoundRobinTag     = "balance"
	OutboundDNSTag            = "dns-out §hide§"
	OutboundDirectFragmentTag = "direct-fragment §hide§"

	WARPConfigTag = "🔒 WARP"

	InboundTUNTag    = "tun-in"
	InboundMixedTag  = "mixed-in"
	InboundTProxy    = "tproxy-in"
	InboundRedirect  = "redirect-in"
	InboundDirectTag = "dns-in"

	RUAdListHardcodedRuleSetTag = "ru-adlist-hardcoded"
	RUYandexRuleSetTag          = "zeon-ru-yandex"
	RUWildberriesRuleSetTag     = "zeon-ru-wildberries"

	// Group interruption is a capability, not a blanket switch behavior.
	// Manual/metric switches preserve user TCP/UDP sessions. Smart Active is
	// granted the capability only so its runtime policy can use it for a
	// confirmed, outbound-specific emergency.
	PreserveExistingUserConnections  = false
	AllowConfirmedEmergencyInterrupt = true
)

var (
	OutboundMainDetour       = OutboundSelectTag
	OutboundWARPConfigDetour = OutboundDirectFragmentTag
	PredefinedOutboundTags   = []string{OutboundDirectTag, OutboundBypassTag, OutboundSelectTag, OutboundURLTestTag, OutboundDNSTag, OutboundDirectFragmentTag, WARPConfigTag}
)

var ruAdListHardcodedDomains = []string{
	"ad.mail.ru",
	"adfox.ru",
	"adlook.me",
	"ads.betweendigital.com",
	"adriver.ru",
	"advarkads.com",
	"advertur.ru",
	"advmaker.ru",
	"an.yandex.ru",
	"between.digital",
	"betweendigital.com",
	"bidvol.com",
	"bodyclick.net",
	"buzzoola.com",
	"directadvert.ru",
	"gnezdo.ru",
	"kadam.net",
	"ladycash.ru",
	"marketgid.com",
	"mc.yandex.ru",
	"mgid.com",
	"mixmarket.biz",
	"otm-r.com",
	"relap.io",
	"rotaban.ru",
	"rs.mail.ru",
	"smi2.ru",
	"soloway.ru",
	"target.my.com",
	"teasernet.com",
	"trafmag.com",
	"videonow.ru",
	"videoroll.net",
}

var ruAdListHardcodedDomainSuffixes = []string{
	".ad.mail.ru",
	".adfox.ru",
	".adlook.me",
	".ads.betweendigital.com",
	".adriver.ru",
	".advarkads.com",
	".advertur.ru",
	".advmaker.ru",
	".an.yandex.ru",
	".between.digital",
	".betweendigital.com",
	".bidvol.com",
	".bodyclick.net",
	".buzzoola.com",
	".directadvert.ru",
	".gnezdo.ru",
	".kadam.net",
	".ladycash.ru",
	".marketgid.com",
	".mc.yandex.ru",
	".mgid.com",
	".mixmarket.biz",
	".otm-r.com",
	".relap.io",
	".rotaban.ru",
	".rs.mail.ru",
	".smi2.ru",
	".soloway.ru",
	".target.my.com",
	".teasernet.com",
	".trafmag.com",
	".videonow.ru",
	".videoroll.net",
}

var ruYandexDomainSuffixes = []string{
	"ya.ru",
	"yandex.ru",
	"yandex.net",
	"yastatic.net",
}

var ruWildberriesDomainSuffixes = []string{
	"wildberries.ru",
	"wb.ru",
	"wbbasket.ru",
	"wbstatic.net",
	"wbcontent.net",
	"rwb.ru",
	"wibes.ru",
}

type ruServiceRoutingPolicy struct {
	ruleSetTag     string
	domainSuffixes []string
	direct         bool
}

// TODO include selectors
func BuildConfig(ctx context.Context, hopts *HiddifyOptions, inputOpt *ReadOptions) (*option.Options, error) {

	input, err := ReadSingOptions(ctx, inputOpt)
	if err != nil {
		return nil, err
	}

	var options option.Options
	if hopts.EnableFullConfig {
		options.Inbounds = input.Inbounds
		options.DNS = input.DNS
		options.Route = input.Route
	}
	ensureBackendHealthConnectionTest(hopts)

	setExperimental(&options, hopts)

	setLog(&options, hopts)
	setInbound(&options, hopts)
	staticIPs := make(map[string][]string)
	// staticIPs["api.cloudflareclient.com"] = []string{"104.16.192.82", "2606:4700::6810:1854", getRandomWarpIP()}
	// setNTP(&options)
	if err := setOutbounds(&options, input, hopts, &staticIPs); err != nil {
		return nil, err
	}
	if err := setDns(&options, hopts, &staticIPs); err != nil {
		return nil, err
	}

	if err := setRoutingOptions(&options, hopts); err != nil {
		return nil, err
	}
	if err := validateAndroidProtectCompatibility(&options, C.IsAndroid); err != nil {
		return nil, err
	}

	return &options, nil
}

func validateAndroidProtectCompatibility(options *option.Options, android bool) error {
	if !android {
		return nil
	}
	if options.Route != nil && options.Route.DefaultInterface != "" {
		return fmt.Errorf("android VPN protect conflict: route.default_interface bypasses platform socket protection")
	}
	for _, outbound := range options.Outbounds {
		dialer, ok := outbound.Options.(option.DialerOptionsWrapper)
		if !ok {
			continue
		}
		dialerOptions := dialer.TakeDialerOptions()
		switch {
		case dialerOptions.BindInterface != "":
			return fmt.Errorf("android VPN protect conflict: outbound bind_interface bypasses platform socket protection")
		case dialerOptions.Inet4BindAddress != nil:
			return fmt.Errorf("android VPN protect conflict: outbound inet4_bind_address bypasses platform socket protection")
		case dialerOptions.Inet6BindAddress != nil:
			return fmt.Errorf("android VPN protect conflict: outbound inet6_bind_address bypasses platform socket protection")
		case dialerOptions.RoutingMark != 0:
			return fmt.Errorf("android VPN protect conflict: outbound routing_mark is unsupported")
		case dialerOptions.NetNs != "":
			return fmt.Errorf("android VPN protect conflict: outbound netns is unsupported")
		}
	}
	return nil
}

func setNTP(options *option.Options) {
	options.NTP = &option.NTPOptions{
		Enabled:       true,
		ServerOptions: option.ServerOptions{ServerPort: 123, Server: "time.apple.com"},
		Interval:      badoption.Duration(12 * time.Hour),
		DialerOptions: option.DialerOptions{
			Detour: OutboundDirectTag,
		},
	}
}

func getHostnameIfNotIP(inp string) (string, error) {
	if inp == "" {
		return "", fmt.Errorf("empty hostname: %s", inp)
	}
	if net.ParseIP(strings.Trim(inp, "[]")) == nil {
		inp2 := inp
		if !strings.Contains(inp, "://") {
			inp2 = "http://" + inp
		}
		u, err := url.Parse(inp2)
		if err != nil {
			return inp, nil
		}
		if host := u.Hostname(); host != "" && net.ParseIP(host) == nil {
			return host, nil
		}
	}
	return "", fmt.Errorf("not a hostname: %s", inp)
}

func setOutbounds(options *option.Options, input *option.Options, opt *HiddifyOptions, staticIPs *map[string][]string) error {
	var outbounds []option.Outbound
	var endpoints []option.Endpoint
	var tags []string
	// OutboundMainProxyTag = OutboundSelectTag
	// inbound==warp over proxies
	// outbound==proxies over warp
	OutboundMainDetour = OutboundSelectTag
	OutboundWARPConfigDetour = OutboundDirectFragmentTag
	hasPsiphon := false
	for _, out := range input.Outbounds {

		if contains(PredefinedOutboundTags, out.Tag) {
			continue
		}
		outbound, err := patchOutbound(out, *opt, staticIPs)
		if err != nil {
			return err
		}
		out = *outbound

		switch out.Type {
		case C.TypeBlock, C.TypeDNS:
			continue
		case C.TypeSelector, C.TypeURLTest:
			continue
		case C.TypeCustom:
			continue
		default:

			if contains([]string{"direct", "bypass", "block"}, out.Tag) {
				continue
			}
			if out.Type == C.TypePsiphon {
				if hasPsiphon {
					continue
				}
				hasPsiphon = true
			}
			if !strings.Contains(out.Tag, "§hide§") {
				tags = append(tags, out.Tag)
			}
			// OutboundWARPConfigDetour = OutboundSelectTag
			out = *patchHiddifyWarpFromConfig(&out, *opt)
			outbounds = append(outbounds, out)
		}
	}

	if opt.Warp.EnableWarp {
		// wg := getOrGenerateWarpLocallyIfNeeded(&opt.Warp)

		// out, err := GenerateWarpSingbox(wg, opt.Warp.CleanIP, opt.Warp.CleanPort, &option.WireGuardHiddify{
		// 	FakePackets:      opt.Warp.FakePackets,
		// 	FakePacketsSize:  opt.Warp.FakePacketSize,
		// 	FakePacketsDelay: opt.Warp.FakePacketDelay,
		// 	FakePacketsMode:  opt.Warp.FakePacketMode,
		// })
		out, err := GenerateWarpSingboxNew("p1", &hiddify.NoiseOptions{})
		if err != nil {
			return fmt.Errorf("failed to generate warp config: %v", err)
		}
		out.Tag = WARPConfigTag
		if opts, ok := out.Options.(*option.WireGuardWARPEndpointOptions); ok {
			if opt.Warp.Mode == "warp_over_proxy" {
				opts.Detour = OutboundSelectTag
				opts.MTU = 1280
			} else {
				opts.Detour = OutboundDirectTag
				opt.MTU = max(opt.MTU, 1340)
			}

		}

		OutboundMainDetour = WARPConfigTag
		// patchWarp(out, opt, true, nil)
		out, err = patchEndpoint(out, *opt, staticIPs)
		if err != nil {
			return err
		}
		endpoints = append(endpoints, *out)
	}
	for _, end := range input.Endpoints {
		if contains(PredefinedOutboundTags, end.Tag) {
			continue
		}
		if opt.Warp.EnableWarp {
			if end.Type == C.TypeWARP {
				if opts, ok := end.Options.(*option.WireGuardWARPEndpointOptions); ok {
					if opts.UniqueIdentifier == "p1" {
						continue
					}
					if opt.Warp.EnableWarp && opt.Warp.Mode == "warp_over_proxy" {
						opt.MTU = max(opt.MTU, 1340)
					}
				}
			}
			if end.Type == C.TypeWireGuard {
				if opts, ok := end.Options.(*option.WireGuardEndpointOptions); ok {
					if opts.PrivateKey == opt.Warp.WireguardConfig.PrivateKey {
						continue
					}
					if opt.Warp.EnableWarp && opt.Warp.Mode == "warp_over_proxy" {
						opt.MTU = max(opt.MTU, 1340)
					}
				}
			}
		}

		out, err := patchEndpoint(&end, *opt, staticIPs)
		if err != nil {
			return err
		}

		if !strings.Contains(out.Tag, "§hide§") {
			tags = append(tags, out.Tag)
		}

		endpoints = append(endpoints, *out)
	}
	// urlTest := option.Outbound{
	// 	Type: C.TypeURLTest,
	// 	Tag:  OutboundURLTestTag,
	// 	Options: &option.URLTestOutboundOptions{
	// 		Outbounds: tags,
	// 		URL:       opt.ConnectionTestUrl,
	// 		URLs:      opt.ConnectionTestUrls,
	// 		Interval:  badoption.Duration(opt.URLTestInterval.Duration()),
	// 		// IdleTimeout: badoption.Duration(opt.URLTestIdleTimeout.Duration()),
	// 		Tolerance:                 1,
	// 		IdleTimeout:               badoption.Duration(opt.URLTestInterval.Duration().Nanoseconds() * 3),
	// 		InterruptExistConnections: true,
	// 	},
	// }
	autoTags, err := filterAutoSelectOutbounds(tags, opt)
	if err != nil {
		return err
	}
	urlTest := option.Outbound{
		Type: C.TypeBalancer,
		Tag:  OutboundURLTestTag,
		Options: &option.BalancerOutboundOptions{
			Outbounds:            autoTags,
			Strategy:             "lowest-delay",
			DelayAcceptableRatio: 2,
			IPv6Mode:             opt.IPv6Mode,
			IPv6CapabilityTTL:    badoption.Duration(10 * time.Minute),
			// URL:       opt.ConnectionTestUrl,
			// URLs:      opt.ConnectionTestUrls,
			// Interval:  badoption.Duration(opt.URLTestInterval.Duration()),
			// IdleTimeout: badoption.Duration(opt.URLTestIdleTimeout.Duration()),
			Tolerance: 1,
			// IdleTimeout:               badoption.Duration(opt.URLTestInterval.Duration().Nanoseconds() * 3),
			InterruptExistConnections: PreserveExistingUserConnections,
		},
	}

	balancerStrategy := opt.BalancerStrategy
	if balancerStrategy == "" {
		balancerStrategy = "round-robin"
	}
	balancer := option.Outbound{
		Type: C.TypeBalancer,
		Tag:  OutboundRoundRobinTag,
		Options: &option.BalancerOutboundOptions{
			Outbounds:            autoTags,
			Strategy:             balancerStrategy,
			DelayAcceptableRatio: 2,
			IPv6Mode:             opt.IPv6Mode,
			IPv6CapabilityTTL:    badoption.Duration(10 * time.Minute),
			// URL:       opt.ConnectionTestUrl,
			// URLs:      opt.ConnectionTestUrls,
			// Interval:  badoption.Duration(opt.URLTestInterval.Duration()),
			// IdleTimeout: badoption.Duration(opt.URLTestIdleTimeout.Duration()),
			Tolerance: 1,
			// IdleTimeout:               badoption.Duration(opt.URLTestInterval.Duration().Nanoseconds() * 3),
			InterruptExistConnections:        balancerStrategy == "smart-active-auto" && AllowConfirmedEmergencyInterrupt,
			SmartActiveDebugForceStatus:      opt.SmartActiveDebugForceStatus,
			SmartActiveDebugForceError:       opt.SmartActiveDebugForceError,
			SmartActiveDebugForceDegradation: opt.SmartActiveDebugForceDegradation,
			SmartActiveDebugRuntimePenalty:   opt.SmartActiveDebugRuntimePenalty,
			SmartActiveDebugRealUserPenalty:  opt.SmartActiveDebugRealUserPenalty,
			SmartActiveDebugForceCandidate:   opt.SmartActiveDebugForceCandidate,
			SmartActiveDebugCandidateScore:   opt.SmartActiveDebugCandidateScore,
		},
	}
	defaultSelect := tags[0]

	for _, tag := range tags {
		if strings.Contains(tag, "§default§") {
			defaultSelect = "§default§"
		}
	}

	selectorTags := tags
	if len(tags) > 1 {
		if OutboundMainDetour == WARPConfigTag {
			outbounds = append([]option.Outbound{urlTest}, outbounds...)
			selectorTags = append([]string{urlTest.Tag}, selectorTags...)
			defaultSelect = urlTest.Tag
		} else {
			outbounds = append([]option.Outbound{balancer, urlTest}, outbounds...)
			selectorTags = append([]string{urlTest.Tag, balancer.Tag}, selectorTags...)
			defaultSelect = balancer.Tag

		}
	}
	preferDefault := false
	for _, tag := range selectorTags {
		if tag == opt.PreferredSelectorOutbound {
			defaultSelect = tag
			preferDefault = true
			break
		}
	}
	selector := option.Outbound{
		Type: C.TypeSelector,
		Tag:  OutboundSelectTag,
		Options: &option.SelectorOutboundOptions{
			Outbounds:                 selectorTags,
			Default:                   defaultSelect,
			ZeonPreferDefault:         preferDefault,
			InterruptExistConnections: PreserveExistingUserConnections,
			IPv6Mode:                  opt.IPv6Mode,
			IPv6CapabilityTTL:         badoption.Duration(10 * time.Minute),
		},
	}
	outbounds = append([]option.Outbound{selector}, outbounds...)

	options.Endpoints = endpoints
	options.Outbounds = append(
		outbounds,
		[]option.Outbound{
			{
				Tag:     OutboundDirectTag,
				Type:    C.TypeDirect,
				Options: &option.DirectOutboundOptions{},
			},
			{
				Tag:  OutboundDirectFragmentTag,
				Type: C.TypeDirect,
				Options: &option.DirectOutboundOptions{
					DialerOptions: option.DialerOptions{
						TCPFastOpen: false,

						TLSFragment: option.TLSFragmentOptions{
							Enabled: true,
							Size:    opt.TLSTricks.FragmentSize,
							Sleep:   opt.TLSTricks.FragmentSleep,
						},
					},
				},
			},
		}...,
	)

	return nil
}

// filterAutoSelectOutbounds limits only the synthetic automatic groups. The
// full selector keeps every leaf so an explicit manual choice still works.
func filterAutoSelectOutbounds(tags []string, opt *HiddifyOptions) ([]string, error) {
	if len(opt.AutoSelectExcludedGroups) == 0 && len(opt.AutoSelectExcludedTags) == 0 {
		return tags, nil
	}
	excludedGroups := make(map[string]struct{}, len(opt.AutoSelectExcludedGroups))
	for _, group := range opt.AutoSelectExcludedGroups {
		excludedGroups[strings.ToLower(strings.TrimSpace(group))] = struct{}{}
	}
	excludedTags := make(map[string]struct{}, len(opt.AutoSelectExcludedTags))
	for _, tag := range opt.AutoSelectExcludedTags {
		excludedTags[tag] = struct{}{}
	}
	filtered := make([]string, 0, len(tags))
	for _, tag := range tags {
		_, exactExcluded := excludedTags[tag]
		if exactExcluded || autoSelectTagMatchesExcludedGroup(tag, excludedGroups) {
			continue
		}
		filtered = append(filtered, tag)
	}
	if len(filtered) == 0 && len(tags) > 0 {
		return nil, fmt.Errorf("automatic selection excludes all %d available outbounds; keep at least one server in automatic selection", len(tags))
	}
	return filtered, nil
}

func autoSelectTagMatchesExcludedGroup(tag string, excludedGroups map[string]struct{}) bool {
	if country := autoSelectCountryFromTag(tag); country != "" {
		if _, excluded := excludedGroups["country:"+country]; excluded {
			return true
		}
	}
	if kind := autoSelectKindFromTag(tag); kind != "" {
		if _, excluded := excludedGroups["kind:"+kind]; excluded {
			return true
		}
	}
	return false
}

func autoSelectCountryFromTag(tag string) string {
	runes := []rune(tag)
	for index := 0; index+1 < len(runes); index++ {
		first, second := runes[index], runes[index+1]
		if first >= 0x1F1E6 && first <= 0x1F1FF && second >= 0x1F1E6 && second <= 0x1F1FF {
			return strings.ToLower(string([]rune{first - 0x1F1E6 + 'A', second - 0x1F1E6 + 'A'}))
		}
	}
	return ""
}

func autoSelectKindFromTag(tag string) string {
	parts := strings.Split(tag, "|")
	if len(parts) < 2 {
		return ""
	}
	replacer := strings.NewReplacer("⚡", "", "📱", "", "\uFE0F", "")
	for _, part := range parts[1:] {
		normalized := strings.ToUpper(strings.TrimSpace(replacer.Replace(part)))
		fields := strings.Fields(normalized)
		if len(fields) > 0 {
			switch fields[0] {
			case "БЫСТРЫЙ":
				return "fast"
			case "СВЯЗЬ":
				return "bypass"
			}
		}
	}
	return ""
}

func isBlockedConnectionTestUrl(d string) bool {
	u, err := url.Parse(d)
	if err != nil {
		return false
	}
	return isBlockedDomain(u.Host)
}

func contains(slice []string, item string) bool {
	for _, s := range slice {
		if s == item {
			return true
		}
	}
	return false
}

func connectionDelayURL(raw string) string {
	raw = strings.TrimSpace(raw)
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.User != nil || strings.HasSuffix(u.Host, ":") {
		return ""
	}
	if port := u.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return ""
		}
	}
	return raw
}

func ensureBackendHealthConnectionTest(hopt *HiddifyOptions) {
	// Keep the ZEON health check first. The latency endpoint is passed
	// separately and must not be inferred from the fallback order.
	if len(hopt.ConnectionTestUrls) == 0 {
		testURL := connectionDelayURL(hopt.ConnectionTestUrl)
		hopt.ConnectionTestUrls = []string{testURL, "https://zeon-vps.link/generate_204", "http://captive.apple.com/generate_204", "https://cp.cloudflare.com", "https://google.com/generate_204"}
		if testURL != "" && isBlockedConnectionTestUrl(testURL) {
			hopt.ConnectionTestUrls = []string{testURL}
		}
	}

	urls := make([]string, 0, len(hopt.ConnectionTestUrls)+1)
	urls = append(urls, zeonBackendHealthURL)
	for _, testURL := range hopt.ConnectionTestUrls {
		if testURL == "" || contains(urls, testURL) {
			continue
		}
		urls = append(urls, testURL)
	}
	hopt.ConnectionTestUrls = urls
}

func setExperimental(options *option.Options, hopt *HiddifyOptions) {
	// ZEON measures latency even when the local Clash controller is disabled.
	options.Experimental = &option.ExperimentalOptions{
		UnifiedDelay: &option.UnifiedDelayOptions{
			Enabled: true,
		},
		Monitoring: &option.MonitoringOptions{
			URLs:              hopt.ConnectionTestUrls,
			DelayURL:          connectionDelayURL(hopt.ConnectionTestUrl),
			Interval:          badoption.Duration(hopt.URLTestInterval.Duration()),
			DebounceWindow:    badoption.Duration(time.Millisecond * 500),
			IdleTimeout:       badoption.Duration(hopt.URLTestInterval.Duration().Nanoseconds() * 3),
			UDPProbeEnabled:   hopt.UDPProbeEnabled || parseEnvBool("ZEON_UDP_PROBE_ENABLED"),
			UDPProbeEndpoint:  envOrDefault("ZEON_UDP_PROBE_ENDPOINT", hopt.UDPProbeEndpoint),
			UDPProbeSecret:    envOrDefault("ZEON_UDP_PROBE_SECRET", hopt.UDPProbeSecret),
			UDPProbeCount:     hopt.UDPProbeCount,
			UDPProbeSize:      hopt.UDPProbeSize,
			UDPProbeInterval:  badoption.Duration(time.Duration(hopt.UDPProbeIntervalMs) * time.Millisecond),
			UDPProbeTimeout:   badoption.Duration(time.Duration(hopt.UDPProbeTimeoutMs) * time.Millisecond),
			UDPProbeCooldown:  badoption.Duration(time.Duration(hopt.UDPProbeCooldownSec) * time.Second),
			UDPProbeTopN:      hopt.UDPProbeTopN,
			IPv6Mode:          hopt.IPv6Mode,
			IPv6CapabilityTTL: badoption.Duration(10 * time.Minute),
		},
	}
	capabilityMonitoringRequired := hopt.IPv6Mode == option.DomainStrategy(C.DomainStrategyPreferIPv4) ||
		hopt.IPv6Mode == option.DomainStrategy(C.DomainStrategyPreferIPv6) ||
		hopt.IPv6Mode == option.DomainStrategy(C.DomainStrategyIPv6Only)
	if hopt.EnableClashApi || capabilityMonitoringRequired {
		options.Experimental.CacheFile = &option.CacheFileOptions{
			Enabled:         true,
			StoreWARPConfig: true,
			Path:            "data/clash.db",
		}
	}
	if hopt.EnableClashApi {
		if hopt.ClashApiSecret == "" {
			hopt.ClashApiSecret = generateRandomString(16)
		}
		options.Experimental.ClashAPI = &option.ClashAPIOptions{
			ExternalController: fmt.Sprintf("%s:%d", "127.0.0.1", hopt.ClashApiPort),
			Secret:             hopt.ClashApiSecret,
		}
	}
}

func parseEnvBool(key string) bool {
	value := strings.ToLower(strings.TrimSpace(os.Getenv(key)))
	return value == "1" || value == "true" || value == "yes" || value == "on"
}

func envOrDefault(key string, fallback string) string {
	value := strings.TrimSpace(os.Getenv(key))
	if value == "" {
		return fallback
	}
	return value
}

func setLog(options *option.Options, opt *HiddifyOptions) {
	options.Log = &option.LogOptions{
		Level:        opt.LogLevel,
		Output:       opt.LogFile,
		Disabled:     false,
		Timestamp:    false,
		DisableColor: true,
	}
}
func isIPv6Supported() bool {
	if C.IsIos || C.IsDarwin {
		return true
	}
	_, err := net.ResolveIPAddr("ip6", "::1")
	return err == nil
}

func dynamicMTUForTransport(transport string) uint32 {
	switch strings.ToLower(strings.TrimSpace(transport)) {
	case "cellular":
		return 1380
	case "wifi", "ethernet":
		return 1460
	default:
		return 1400
	}
}

func clampMTU(mtu uint32) uint32 {
	if mtu < 576 {
		return 576
	}
	if mtu > 9000 {
		return 9000
	}
	return mtu
}

func resolveEffectiveTunMTU(hopt *HiddifyOptions) uint32 {
	mode := strings.ToLower(strings.TrimSpace(hopt.NetworkMtuMode))
	if mode == "" {
		mode = "dynamic"
	}

	effective := hopt.MTU
	switch mode {
	case "dynamic":
		effective = dynamicMTUForTransport(hopt.NetworkTransportType)
		if hopt.NetworkInterfaceMTU > 0 {
			effective = uint32(hopt.NetworkInterfaceMTU)
		}
	case "fixed", "manual", "static":
		if effective == 0 {
			effective = 1500
		}
	default:
		if effective == 0 {
			effective = dynamicMTUForTransport(hopt.NetworkTransportType)
		}
	}

	effective = clampMTU(effective)
	fmt.Printf(
		"Effective MTU selected: mode=%s transport=%s iface_mtu=%d configured=%d effective=%d\n",
		mode,
		hopt.NetworkTransportType,
		hopt.NetworkInterfaceMTU,
		hopt.MTU,
		effective,
	)
	return effective
}

func toRouteActionForUserRule(outbound Outbound) option.RuleAction {
	switch outbound {
	case Outbound_direct:
		return option.RuleAction{
			Action: C.RuleActionTypeRoute,
			RouteOptions: option.RouteActionOptions{
				Outbound: OutboundDirectTag,
			},
		}
	case Outbound_direct_with_fragment:
		return option.RuleAction{
			Action: C.RuleActionTypeRoute,
			RouteOptions: option.RouteActionOptions{
				Outbound: OutboundDirectFragmentTag,
			},
		}
	case Outbound_block:
		return option.RuleAction{
			Action: C.RuleActionTypeReject,
			RejectOptions: option.RejectActionOptions{
				Method: C.RuleActionRejectMethodDefault,
			},
		}
	default:
		return option.RuleAction{
			Action: C.RuleActionTypeRoute,
			RouteOptions: option.RouteActionOptions{
				Outbound: OutboundMainDetour,
			},
		}
	}
}

func toProtocolString(p Protocol) string {
	switch p {
	case Protocol_tls:
		return "tls"
	case Protocol_http:
		return "http"
	case Protocol_quic:
		return C.ProtocolQUIC
	case Protocol_stun:
		return "stun"
	case Protocol_dns:
		return C.ProtocolDNS
	case Protocol_bittorrent:
		return "bittorrent"
	default:
		return ""
	}
}

func toNetworkString(n Network) string {
	switch n {
	case Network_tcp:
		return "tcp"
	case Network_udp:
		return "udp"
	default:
		return ""
	}
}

func orderedEnabledUserRules(rules []Rule) []*Rule {
	if len(rules) == 0 {
		return nil
	}
	ordered := make([]*Rule, 0, len(rules))
	for index := range rules {
		rule := &rules[index]
		if !rule.Enabled {
			continue
		}
		ordered = append(ordered, rule)
	}
	sort.SliceStable(ordered, func(i, j int) bool {
		return ordered[i].ListOrder < ordered[j].ListOrder
	})
	return ordered
}

func buildUserRouteRules(rules []Rule) []option.Rule {
	ordered := orderedEnabledUserRules(rules)
	routeRules := make([]option.Rule, 0, len(ordered))
	for _, r := range ordered {
		raw := option.RawDefaultRule{
			RuleSet:         r.RuleSets,
			PackageName:     r.PackageNames,
			ProcessName:     r.ProcessNames,
			ProcessPath:     r.ProcessPaths,
			PortRange:       r.PortRanges,
			SourcePortRange: r.SourcePortRanges,
			IPCIDR:          r.IpCidrs,
			SourceIPCIDR:    r.SourceIpCidrs,
			Domain:          r.Domains,
			DomainSuffix:    r.DomainSuffixes,
			DomainKeyword:   r.DomainKeywords,
			DomainRegex:     r.DomainRegexes,
		}
		if network := toNetworkString(r.Network); network != "" {
			raw.Network = []string{network}
		}
		for _, protocol := range r.Protocols {
			if p := toProtocolString(protocol); p != "" {
				raw.Protocol = append(raw.Protocol, p)
			}
		}

		def := option.DefaultRule{
			RawDefaultRule: raw,
			RuleAction:     toRouteActionForUserRule(r.Outbound),
		}
		if !def.IsValid() {
			continue
		}
		routeRules = append(routeRules, option.Rule{
			Type:           C.RuleTypeDefault,
			DefaultOptions: def,
		})
	}
	return routeRules
}

func buildUserDNSRules(rules []Rule, hopt *HiddifyOptions) []option.DefaultDNSRule {
	ordered := orderedEnabledUserRules(rules)
	dnsRules := make([]option.DefaultDNSRule, 0, len(ordered))
	for _, rule := range ordered {
		// Address-only rules are evaluated after resolution by the route
		// engine. Installing an empty pre-resolution DNS matcher for them
		// would accidentally turn the rule into a global DNS policy.
		if len(rule.RuleSets) == 0 &&
			len(rule.Domains) == 0 &&
			len(rule.DomainSuffixes) == 0 &&
			len(rule.DomainKeywords) == 0 &&
			len(rule.DomainRegexes) == 0 {
			continue
		}
		raw := option.RawDefaultDNSRule{
			RuleSet:       rule.RuleSets,
			Domain:        rule.Domains,
			DomainSuffix:  rule.DomainSuffixes,
			DomainKeyword: rule.DomainKeywords,
			DomainRegex:   rule.DomainRegexes,
		}

		var action option.DNSRuleAction
		switch rule.Outbound {
		case Outbound_direct, Outbound_direct_with_fragment:
			action = option.DNSRuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.DNSRouteActionOptions{
					Server:         DNSMultiDirectTag,
					Strategy:       hopt.DirectDnsDomainStrategy,
					RewriteTTL:     &DEFAULT_DNS_TTL,
					BypassIfFailed: true,
				},
			}
		case Outbound_block:
			rejectRCode := option.DNSRCode(sdns.RcodeRefused)
			action = option.DNSRuleAction{
				Action: C.RuleActionTypePredefined,
				PredefinedOptions: option.DNSRouteActionPredefined{
					Rcode: &rejectRCode,
				},
			}
		default:
			action = option.DNSRuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.DNSRouteActionOptions{
					Server:         DNSMultiRemoteTag,
					Strategy:       hopt.RemoteDnsDomainStrategy,
					RewriteTTL:     &DEFAULT_DNS_TTL,
					BypassIfFailed: true,
				},
			}
		}
		dnsRules = append(dnsRules, option.DefaultDNSRule{
			RawDefaultDNSRule: raw,
			DNSRuleAction:     action,
		})
	}
	return dnsRules
}

func setInbound(options *option.Options, hopt *HiddifyOptions) {
	// var inboundDomainStrategy option.DomainStrategy
	// if !opt.ResolveDestination {
	// 	inboundDomainStrategy = option.DomainStrategy(dns.DomainStrategyAsIS)
	// } else {
	// 	inboundDomainStrategy = opt.IPv6Mode
	// }
	// The local presence of an IPv6 loopback does not mean that the selected
	// outbound has working IPv6 egress.  In IPv4-only mode, do not advertise an
	// IPv6 address on the TUN and let applications select an unusable family.
	ipv6Enable := isIPv6Supported() && hopt.IPv6Mode != option.DomainStrategy(C.DomainStrategyIPv4Only)
	if hopt.EnableTun {
		effectiveMTU := resolveEffectiveTunMTU(hopt)

		opts := option.TunInboundOptions{
			Stack:       hopt.TUNStack,
			MTU:         effectiveMTU,
			AutoRoute:   true,
			StrictRoute: hopt.StrictRoute,

			// EndpointIndependentNat: true,
			// GSO:                    runtime.GOOS != "windows",

		}
		tunInbound := option.Inbound{
			Type: C.TypeTun,
			Tag:  InboundTUNTag,

			Options: &opts,
		}
		// switch hopt.IPv6Mode {
		// case option.DomainStrategy(dns.DomainStrategyUseIPv4):
		// 	opts.Address = []netip.Prefix{
		// 		netip.MustParsePrefix("172.19.0.1/28"),
		// 	}
		// case option.DomainStrategy(dns.DomainStrategyUseIPv6):
		// 	opts.Address = []netip.Prefix{
		// 		netip.MustParsePrefix("fdfe:dcba:9876::1/126"),
		// 	}
		// default:

		// }
		opts.Address = []netip.Prefix{netip.MustParsePrefix("172.19.0.1/28")}
		if ipv6Enable {
			opts.Address = append(opts.Address, netip.MustParsePrefix("fdfe:dcba:9876::1/126"))
		}

		options.Inbounds = append(options.Inbounds, tunInbound)

	}

	binds := []string{}

	if hopt.AllowConnectionFromLAN {
		if ipv6Enable {
			binds = append(binds, "::")
		} else {
			binds = append(binds, "0.0.0.0")
		}
	} else {
		if ipv6Enable {
			binds = append(binds, "::1")
		}
		binds = append(binds, "127.0.0.1")
	}

	for _, bind := range binds {
		addr := badoption.Addr(netip.MustParseAddr(bind))

		options.Inbounds = append(
			options.Inbounds,
			option.Inbound{
				Type: C.TypeMixed,
				Tag:  InboundMixedTag + bind,
				Options: &option.HTTPMixedInboundOptions{
					ListenOptions: option.ListenOptions{
						Listen:     &addr,
						ListenPort: hopt.MixedPort,
						// InboundOptions: option.InboundOptions{
						// 	SniffEnabled:             true,
						// 	SniffOverrideDestination: true,
						// 	DomainStrategy:           inboundDomainStrategy,
						// },
					},
					SetSystemProxy: hopt.SetSystemProxy,
				},
			},
		)
		if C.IsLinux && !C.IsAndroid && hopt.TProxyPort > 0 && hutils.IsAdmin() {
			options.Inbounds = append(
				options.Inbounds,
				option.Inbound{
					Type: C.TypeTProxy,
					Tag:  InboundTProxy + bind,
					Options: &option.TProxyInboundOptions{
						ListenOptions: option.ListenOptions{
							Listen:     &addr,
							ListenPort: hopt.TProxyPort,
						},
					},
				},
			)
		}
		if (C.IsLinux || C.IsDarwin) && !C.IsAndroid && hopt.RedirectPort > 0 {
			options.Inbounds = append(
				options.Inbounds,
				option.Inbound{
					Type: C.TypeRedirect,
					Tag:  InboundRedirect + bind,
					Options: &option.RedirectInboundOptions{
						ListenOptions: option.ListenOptions{
							Listen:     &addr,
							ListenPort: hopt.RedirectPort,
						},
					},
				},
			)
		}
		if hopt.DirectPort > 0 {
			options.Inbounds = append(
				options.Inbounds,
				option.Inbound{
					Type: C.TypeDirect,
					Tag:  InboundDirectTag + bind,
					Options: &option.DirectInboundOptions{
						ListenOptions: option.ListenOptions{
							Listen:     &addr,
							ListenPort: hopt.DirectPort,
						},
					},
				},
			)
		}
	}
}

func setRoutingOptions(options *option.Options, hopt *HiddifyOptions) error {
	// Android's IPv4-only VPN can still receive AAAA questions. With an
	// automatic remote strategy the selector can reject the resolver dial
	// as IPv6, leaving the app waiting for a DNS response. Let the DNS
	// client answer NODATA locally after the ad/reject rules have matched.
	if C.IsAndroid && hopt.IPv6Mode == option.DomainStrategy(C.DomainStrategyIPv4Only) &&
		hopt.RemoteDnsDomainStrategy == option.DomainStrategy(C.DomainStrategyAsIS) {
		routing := *hopt
		routing.RemoteDnsDomainStrategy = hopt.IPv6Mode
		hopt = &routing
	}
	dnsRules := []option.DefaultDNSRule{}
	routeRules := []option.Rule{}
	rulesets := []option.RuleSet{}
	regionDomainSuffixes := []string{"." + hopt.Region}
	// if opt.EnableTun && runtime.GOOS == "android" {
	// 	// routeRules = append(
	// 	// 	routeRules,
	// 	// 	option.Rule{
	// 	// 		Type: C.RuleTypeDefault,

	// 	// 		DefaultOptions: option.DefaultRule{
	// 	// 			Inbound:     []string{InboundTUNTag},
	// 	// 			PackageName: []string{"app.hiddify.com"},
	// 	// 			Outbound:    OutboundBypassTag,
	// 	// 		},
	// 	// 	},
	// 	// )
	// }
	// if opt.EnableTun && runtime.GOOS == "windows" {
	// 	// routeRules = append(
	// 	// 	routeRules,
	// 	// 	option.Rule{
	// 	// 		Type: C.RuleTypeDefault,
	// 	// 		DefaultOptions: option.DefaultRule{
	// 	// 			ProcessName: []string{"Hiddify", "Hiddify.exe", "HiddifyCli", "HiddifyCli.exe"},
	// 	// 			Outbound:    OutboundBypassTag,
	// 	// 		},
	// 	// 	},
	// 	// )
	// }

	// dnsRules = append(dnsRules, option.DefaultDNSRule{
	// 	RawDefaultDNSRule: option.RawDefaultDNSRule{},
	// 	DNSRuleAction: option.DNSRuleAction{
	// 		Action: C.RuleActionTypeRoute,
	// 		RouteOptions: option.DNSRouteActionOptions{
	// 			Server:         DNSStaticTag,
	// 			BypassIfFailed: false,
	// 		},
	// 	},
	// },
	// )
	// A preset list of health targets can omit the user's latency endpoint.
	// Apply the same DNS rule without changing health targets or their order.
	dnsOpts := *hopt
	if options.Experimental != nil && options.Experimental.Monitoring != nil {
		delayURL := options.Experimental.Monitoring.DelayURL
		if delayURL != "" && !contains(hopt.ConnectionTestUrls, delayURL) {
			dnsOpts.ConnectionTestUrls = append(slices.Clone(hopt.ConnectionTestUrls), delayURL)
		}
	}
	forceDirectRules, err := addForceDirect(options, &dnsOpts)
	if err != nil {
		return err
	}

	dnsRules = append(dnsRules, forceDirectRules...)

	routeRules = append(routeRules, option.Rule{
		Type: C.RuleTypeDefault,
		DefaultOptions: option.DefaultRule{
			RuleAction: option.RuleAction{
				Action: C.RuleActionTypeSniff,
			},
		},
	})
	routeRules = append(routeRules, option.Rule{
		Type: C.RuleTypeDefault,
		DefaultOptions: option.DefaultRule{
			RawDefaultRule: option.RawDefaultRule{
				Protocol: []string{C.ProtocolDNS},
			},
			RuleAction: option.RuleAction{
				Action: C.RuleActionTypeHijackDNS,
			},
		},
	})

	routeRules = append(routeRules, option.Rule{
		Type: C.RuleTypeDefault,

		DefaultOptions: option.DefaultRule{
			RawDefaultRule: option.RawDefaultRule{
				IPCIDR: []string{
					"10.10.34.0/24",
					"2001:4188:2:600:10:10:34:0/120",
				},
			},
			RuleAction: option.RuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.RouteActionOptions{
					Outbound: OutboundMainDetour,
				},
			},
		},
	})
	appendInternalDirectRoutes(&dnsRules, &routeRules, options, hopt)

	// Mandatory and explicit user rules keep their priority. The generated
	// DIRECT catch-all and package routes must not short-circuit ad rejection
	// for a connection whose address was already resolved by the application.
	split := len(hopt.Rules)
	if n := hopt.AutomaticRuleCount; n > 0 && n <= split {
		split -= n
	}
	routeRules = append(routeRules, buildUserRouteRules(hopt.Rules[:split])...)
	dnsRules = append(dnsRules, buildUserDNSRules(hopt.Rules[:split], hopt)...)
	adsRouteIndex, adsDNSIndex := len(routeRules), len(dnsRules)
	routeRules = append(routeRules, buildUserRouteRules(hopt.Rules[split:])...)
	dnsRules = append(dnsRules, buildUserDNSRules(hopt.Rules[split:], hopt)...)
	// Russia still places profile policy after RU destinations.
	if hopt.Region != "ru" {
		routeRules = append(routeRules, buildUserRouteRules(hopt.ProfileRules)...)
		dnsRules = append(dnsRules, buildUserDNSRules(hopt.ProfileRules, hopt)...)
	}
	hasAutomaticRoutes := len(routeRules) > adsRouteIndex
	// {
	// 	Type: C.RuleTypeDefault,
	// 	DefaultOptions: option.DefaultRule{
	// 		ClashMode: "Direct",
	// 		Outbound:  OutboundDirectTag,
	// 	},
	// },
	// {
	// 	Type: C.RuleTypeDefault,
	// 	DefaultOptions: option.DefaultRule{
	// 		ClashMode: "Global",
	// 		Outbound:  OutboundMainProxyTag,
	// 	},
	// },	}

	// Russia mode always keeps private/LAN destinations on the ordinary
	// network. Explicit user rules are appended above this invariant and can
	// still override it intentionally.
	if hopt.BypassLAN || hopt.Region == "ru" {
		routeRules = append(
			routeRules,
			option.Rule{
				Type: C.RuleTypeDefault,
				DefaultOptions: option.DefaultRule{
					RawDefaultRule: option.RawDefaultRule{
						IPIsPrivate: true,
					},
					RuleAction: option.RuleAction{
						Action: C.RuleActionTypeRoute,
						RouteOptions: option.RouteActionOptions{
							Outbound: OutboundDirectTag,
						},
					},
				},
			},
		)
	}

	// for _, rule := range opt.Rules {
	// 	routeRule := rule.MakeRule()
	// 	switch rule.Outbound {
	// 	case "bypass":
	// 		routeRule.Outbound = OutboundBypassTag
	// 	case "block":
	// 		routeRule.Outbound = OutboundBlockTag
	// 	case "proxy":
	// 		routeRule.Outbound = OutboundMainProxyTag
	// 	}

	// 	if routeRule.IsValid() {
	// 		routeRules = append(
	// 			routeRules,
	// 			option.Rule{
	// 				Type:           C.RuleTypeDefault,
	// 				DefaultOptions: routeRule,
	// 			},
	// 		)
	// 	}

	// 	dnsRule := rule.MakeDNSRule()
	// 	switch rule.Outbound {
	// 	case "bypass":
	// 		dnsRule.Server = DNSDirectTag
	// 	case "block":
	// 		dnsRule.Server = DNSBlockTag
	// 		dnsRule.DisableCache = true
	// 	case "proxy":
	// 		if opt.EnableFakeDNS {
	// 			fakeDnsRule := dnsRule
	// 			fakeDnsRule.Server = DNSFakeTag
	// 			fakeDnsRule.Inbound = []string{InboundTUNTag, InboundMixedTag}
	// 			dnsRules = append(dnsRules, fakeDnsRule)
	// 		}
	// 		dnsRule.Server = DNSRemoteTag
	// 	}
	// 	dnsRules = append(dnsRules, dnsRule)
	// }
	rejectRCode := (option.DNSRCode(sdns.RcodeRefused))
	rejectDnsAction := option.DNSRuleAction{
		Action: C.RuleActionTypePredefined,
		PredefinedOptions: option.DNSRouteActionPredefined{
			Rcode: &rejectRCode,
		},
	}
	managedRuleSets, managedErr := readManagedRURuleSets(managedRURuleSetBundleFile)
	if managedErr != nil {
		// Managed policy is optional. Embedded routing and the hardcoded ads
		// fallback keep VPN startup available while active/LKG is unavailable.
		fmt.Printf("Ignoring invalid managed rule-set bundle: %v\n", managedErr)
		managedRuleSets = nil
	}
	if hopt.BlockAds {
		rulesets = append(rulesets, option.RuleSet{
			Type: C.RuleSetTypeInline,
			Tag:  RUAdListHardcodedRuleSetTag,
			InlineOptions: option.PlainRuleSet{
				Rules: []option.HeadlessRule{
					{
						Type: C.RuleTypeDefault,
						DefaultOptions: option.DefaultHeadlessRule{
							Domain:       ruAdListHardcodedDomains,
							DomainSuffix: ruAdListHardcodedDomainSuffixes,
						},
					},
				},
			},
		})
		managedAdsTag := appendManagedAdsRuleSet(&rulesets, managedRuleSets)
		embeddedAdsTag := appendEmbeddedAdsRuleSet(&rulesets)
		rulesets = append(rulesets, option.RuleSet{
			Type:   C.RuleSetTypeRemote,
			Tag:    "geosite-malware",
			Format: C.RuleSetFormatBinary,
			RemoteOptions: option.RemoteRuleSet{
				URL:            "https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/block/geosite-malware.srs",
				UpdateInterval: badoption.Duration(5 * time.Hour * 24),
				DownloadDetour: OutboundSelectTag,
			},
		})
		rulesets = append(rulesets, option.RuleSet{
			Type:   C.RuleSetTypeRemote,
			Tag:    "geosite-phishing",
			Format: C.RuleSetFormatBinary,
			RemoteOptions: option.RemoteRuleSet{
				URL:            "https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/block/geosite-phishing.srs",
				UpdateInterval: badoption.Duration(5 * time.Hour * 24),
				DownloadDetour: OutboundSelectTag,
			},
		})
		rulesets = append(rulesets, option.RuleSet{
			Type:   C.RuleSetTypeRemote,
			Tag:    "geosite-cryptominers",
			Format: C.RuleSetFormatBinary,
			RemoteOptions: option.RemoteRuleSet{
				URL:            "https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/block/geosite-cryptominers.srs",
				UpdateInterval: badoption.Duration(5 * time.Hour * 24),
				DownloadDetour: OutboundSelectTag,
			},
		})
		rulesets = append(rulesets, option.RuleSet{
			Type:   C.RuleSetTypeRemote,
			Tag:    "geoip-phishing",
			Format: C.RuleSetFormatBinary,
			RemoteOptions: option.RemoteRuleSet{
				URL:            "https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/block/geoip-phishing.srs",
				UpdateInterval: badoption.Duration(5 * time.Hour * 24),
				DownloadDetour: OutboundSelectTag,
			},
		})
		rulesets = append(rulesets, option.RuleSet{
			Type:   C.RuleSetTypeRemote,
			Tag:    "geoip-malware",
			Format: C.RuleSetFormatBinary,
			RemoteOptions: option.RemoteRuleSet{
				URL:            "https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/block/geoip-malware.srs",
				UpdateInterval: badoption.Duration(5 * time.Hour * 24),
				DownloadDetour: OutboundSelectTag,
			},
		})

		adsRouteRuleSets := []string{
			RUAdListHardcodedRuleSetTag,
			"geosite-malware",
			"geosite-phishing",
			"geosite-cryptominers",
			"geoip-malware",
			"geoip-phishing",
		}
		adsDNSRuleSets := []string{
			RUAdListHardcodedRuleSetTag,
			"geosite-malware",
			"geosite-phishing",
			"geosite-cryptominers",
		}
		if embeddedAdsTag != "" {
			adsRouteRuleSets = append([]string{embeddedAdsTag}, adsRouteRuleSets...)
			adsDNSRuleSets = append([]string{embeddedAdsTag}, adsDNSRuleSets...)
		}
		if managedAdsTag != "" {
			adsRouteRuleSets = append([]string{managedAdsTag}, adsRouteRuleSets...)
			adsDNSRuleSets = append([]string{managedAdsTag}, adsDNSRuleSets...)
		}
		// With no automatic route to preempt, keep LAN before the block list.
		if !hasAutomaticRoutes {
			adsRouteIndex = len(routeRules)
		}
		routeRules = slices.Insert(routeRules, adsRouteIndex, option.Rule{
			Type: C.RuleTypeDefault,
			DefaultOptions: option.DefaultRule{
				RawDefaultRule: option.RawDefaultRule{
					RuleSet: adsRouteRuleSets,
				},
				RuleAction: option.RuleAction{
					Action: C.RuleActionTypeReject,
					RejectOptions: option.RejectActionOptions{
						Method: C.RuleActionRejectMethodDefault,
					},
				},
			},
		})
		dnsRules = slices.Insert(dnsRules, adsDNSIndex, option.DefaultDNSRule{
			RawDefaultDNSRule: option.RawDefaultDNSRule{
				RuleSet: adsDNSRuleSets,
			},
			DNSRuleAction: rejectDnsAction,
		})
	}
	if hopt.RouteOptions.BlockQuic {
		routeRules = append(routeRules, option.Rule{
			Type: C.RuleTypeDefault,
			DefaultOptions: option.DefaultRule{
				RawDefaultRule: option.RawDefaultRule{
					Protocol: []string{C.ProtocolQUIC},
				},
				RuleAction: option.RuleAction{
					Action: C.RuleActionTypeReject,
					RejectOptions: option.RejectActionOptions{
						Method: C.RuleActionRejectMethodDefault,
					},
				},
			},
		})
	}
	if hopt.Region == "ru" {
		appendManagedRURouting(&dnsRules, &routeRules, &rulesets, hopt, managedRuleSets)
		appendRUServiceRoutingPolicy(
			&dnsRules,
			&routeRules,
			&rulesets,
			hopt,
			ruServiceRoutingPolicy{
				ruleSetTag:     RUYandexRuleSetTag,
				domainSuffixes: ruYandexDomainSuffixes,
				direct:         ruYandexRussiaDirect,
			},
		)
		appendRUServiceRoutingPolicy(
			&dnsRules,
			&routeRules,
			&rulesets,
			hopt,
			ruServiceRoutingPolicy{
				ruleSetTag:     RUWildberriesRuleSetTag,
				domainSuffixes: ruWildberriesDomainSuffixes,
				direct:         ruWildberriesRussiaDirect,
			},
		)
		appendBundledRUDestinationRouting(&dnsRules, &routeRules, &rulesets, hopt)
		// Profile/global policy is deliberately late in Russia mode: it cannot
		// preempt LAN, security, service-family, RU-domain, or RU-IP DIRECT
		// decisions. Explicit user rules remain in the early bucket above.
		dnsRules = append(dnsRules, buildUserDNSRules(hopt.ProfileRules, hopt)...)
		routeRules = append(routeRules, buildUserRouteRules(hopt.ProfileRules)...)
	} else if hopt.Region != "other" {
		dnsRules = append(dnsRules, option.DefaultDNSRule{
			RawDefaultDNSRule: option.RawDefaultDNSRule{
				DomainSuffix: regionDomainSuffixes,
			},
			DNSRuleAction: option.DNSRuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.DNSRouteActionOptions{
					Server:         DNSMultiDirectTag,
					Strategy:       hopt.DirectDnsDomainStrategy,
					RewriteTTL:     &DEFAULT_DNS_TTL,
					BypassIfFailed: true,
				},
			},
		})
		routeRules = append(routeRules, option.Rule{
			Type: C.RuleTypeDefault,
			DefaultOptions: option.DefaultRule{
				RawDefaultRule: option.RawDefaultRule{
					DomainSuffix: regionDomainSuffixes,
				},
				RuleAction: option.RuleAction{
					Action: C.RuleActionTypeRoute,
					RouteOptions: option.RouteActionOptions{
						Outbound: OutboundDirectTag,
					},
				},
			},
		})

		dnsRules = append(dnsRules, option.DefaultDNSRule{
			RawDefaultDNSRule: option.RawDefaultDNSRule{

				RuleSet: []string{
					"geosite-" + hopt.Region,
				},
			},
			DNSRuleAction: option.DNSRuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.DNSRouteActionOptions{
					Server:         DNSMultiDirectTag,
					Strategy:       hopt.DirectDnsDomainStrategy,
					RewriteTTL:     &DEFAULT_DNS_TTL,
					BypassIfFailed: true,
				},
			},
		})

		rulesets = append(rulesets, option.RuleSet{
			Type:   C.RuleSetTypeRemote,
			Tag:    "geoip-" + hopt.Region,
			Format: C.RuleSetFormatBinary,
			RemoteOptions: option.RemoteRuleSet{
				URL:            "https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/country/geoip-" + hopt.Region + ".srs",
				UpdateInterval: badoption.Duration(5 * time.Hour * 24),
				DownloadDetour: OutboundSelectTag,
			},
		})
		rulesets = append(rulesets, option.RuleSet{
			Type:   C.RuleSetTypeRemote,
			Tag:    "geosite-" + hopt.Region,
			Format: C.RuleSetFormatBinary,
			RemoteOptions: option.RemoteRuleSet{
				URL:            "https://raw.githubusercontent.com/hiddify/hiddify-geo/rule-set/country/geosite-" + hopt.Region + ".srs",
				UpdateInterval: badoption.Duration(5 * time.Hour * 24),
				DownloadDetour: OutboundSelectTag,
			},
		})

		routeRules = append(routeRules, option.Rule{
			Type: C.RuleTypeDefault,
			DefaultOptions: option.DefaultRule{
				RawDefaultRule: option.RawDefaultRule{
					RuleSet: []string{
						"geoip-" + hopt.Region,
						"geosite-" + hopt.Region,
					},
				},
				RuleAction: option.RuleAction{
					Action: C.RuleActionTypeRoute,
					RouteOptions: option.RouteActionOptions{
						Outbound: OutboundDirectTag,
					},
				},
			},
		})
	}
	options.Route = &option.RouteOptions{
		Rules:               routeRules,
		Final:               OutboundMainDetour,
		AutoDetectInterface: (!C.IsAndroid && !C.IsIos) && (hopt.EnableTun || hopt.EnableTunService),
		DefaultDomainResolver: &option.DomainResolveOptions{
			Server:   DNSMultiDirectTag,
			Strategy: hopt.DirectDnsDomainStrategy,
		},
		// OverrideAndroidVPN: hopt.EnableTun && C.IsAndroid,
		RuleSet:     rulesets,
		FindProcess: false,
		// GeoIP: &option.GeoIPOptions{
		// 	Path: opt.GeoIPPath,
		// },
		// Geosite: &option.GeositeOptions{
		// 	Path: opt.GeoSitePath,
		// },
	}
	// if opt.EnableDNSRouting {
	if fakeDNSEnabled(hopt) {
		// inbounds := []string{InboundTUNTag}
		// for _, inp := range options.Inbounds {
		// 	if strings.Contains(inp.Tag, InboundDirectTag) || strings.Contains(inp.Tag, InboundRedirect) || strings.Contains(inp.Tag, InboundTProxy) {
		// 		inbounds = append(inbounds, inp.Tag)
		// 	}
		// }
		dnsRules = append(
			dnsRules,
			option.DefaultDNSRule{
				RawDefaultDNSRule: option.RawDefaultDNSRule{
					// Inbound: inbounds,
					QueryType: badoption.Listable[option.DNSQueryType]{
						option.DNSQueryType(mDNS.StringToType["A"]),
						option.DNSQueryType(mDNS.StringToType["AAAA"]),
					},
				},
				DNSRuleAction: option.DNSRuleAction{
					Action: C.RuleActionTypeRoute,
					RouteOptions: option.DNSRouteActionOptions{
						Server:         DNSFakeTag,
						Strategy:       hopt.RemoteDnsDomainStrategy,
						RewriteTTL:     &DEFAULT_DNS_TTL,
						DisableCache:   true,
						BypassIfFailed: false,
					},
				},
			})

	}

	dnsRules = append(dnsRules, option.DefaultDNSRule{
		RawDefaultDNSRule: option.RawDefaultDNSRule{},
		DNSRuleAction: option.DNSRuleAction{
			Action: C.RuleActionTypeRoute,
			RouteOptions: option.DNSRouteActionOptions{
				Server:         DNSMultiRemoteTag,
				Strategy:       hopt.RemoteDnsDomainStrategy,
				RewriteTTL:     &DEFAULT_DNS_TTL,
				BypassIfFailed: false,
			},
		},
	},
	)
	// dnsRules = append(dnsRules, option.DefaultDNSRule{
	// 	RawDefaultDNSRule: option.RawDefaultDNSRule{},
	// 	DNSRuleAction: option.DNSRuleAction{
	// 		Action: C.RuleActionTypeRoute,
	// 		RouteOptions: option.DNSRouteActionOptions{
	// 			Server:         DNSRemoteTagFallback,
	// 			Strategy:       hopt.RemoteDnsDomainStrategy,
	// 			RewriteTTL:     &DEFAULT_DNS_TTL,
	// 			BypassIfFailed: false,
	// 		},
	// 	},
	// },
	// )

	// dnsRules = append(dnsRules, option.DefaultDNSRule{

	// 	RawDefaultDNSRule: option.RawDefaultDNSRule{},
	// 	DNSRuleAction: option.DNSRuleAction{
	// 		Action: C.RuleActionTypeRoute,
	// 		RouteOptions: option.DNSRouteActionOptions{
	// 			Server:         DNSTricksDirectTag,
	// 			BypassIfFailed: false,
	// 		},
	// 	},
	// },
	// )
	// dnsRules = append(dnsRules, option.DefaultDNSRule{
	// 	RawDefaultDNSRule: option.RawDefaultDNSRule{},
	// 	DNSRuleAction: option.DNSRuleAction{
	// 		Action: C.RuleActionTypeRoute,
	// 		RouteOptions: option.DNSRouteActionOptions{
	// 			Server:         DNSDirectTag,
	// 			BypassIfFailed: false,
	// 		},
	// 	},
	// },
	// )
	// dnsRules = append(dnsRules, option.DefaultDNSRule{
	// 	RawDefaultDNSRule: option.RawDefaultDNSRule{},
	// 	DNSRuleAction: option.DNSRuleAction{
	// 		Action: C.RuleActionTypeRoute,
	// 		RouteOptions: option.DNSRouteActionOptions{
	// 			Server: DNSLocalTag,
	// 			// BypassIfFailed: false,
	// 		},
	// 	},
	// },
	// )

	for _, dnsRule := range dnsRules {
		if dnsRule.IsValid() {
			options.DNS.Rules = append(
				options.DNS.Rules,
				option.DNSRule{
					Type:           C.RuleTypeDefault,
					DefaultOptions: dnsRule,
				},
			)
		}
	}
	// }
	return nil
}

func fakeDNSEnabled(hopt *HiddifyOptions) bool {
	// A fake address hides the real resolved destination from the post-DNS
	// zapret-ru-ip matcher. Keep FakeDNS behavior unchanged for every other
	// preset, but disable it in Russia so non-RU hostnames on Russian IPv4/IPv6
	// destinations still reach the IP rule set.
	return hopt.EnableFakeDNS && hopt.Region != "ru"
}

func appendInternalDirectRoutes(
	dnsRules *[]option.DefaultDNSRule,
	routeRules *[]option.Rule,
	options *option.Options,
	hopt *HiddifyOptions,
) {
	if options.NTP == nil || !options.NTP.Enabled || options.NTP.Server == "" {
		return
	}
	internalDomains := []string{options.NTP.Server}
	*dnsRules = append(*dnsRules, option.DefaultDNSRule{
		RawDefaultDNSRule: option.RawDefaultDNSRule{
			Domain: internalDomains,
		},
		DNSRuleAction: option.DNSRuleAction{
			Action: C.RuleActionTypeRoute,
			RouteOptions: option.DNSRouteActionOptions{
				Server:         DNSMultiDirectTag,
				Strategy:       hopt.DirectDnsDomainStrategy,
				RewriteTTL:     &DEFAULT_DNS_TTL,
				DisableCache:   false,
				BypassIfFailed: true,
			},
		},
	})
	*routeRules = append(*routeRules, option.Rule{
		Type: C.RuleTypeDefault,
		DefaultOptions: option.DefaultRule{
			RawDefaultRule: option.RawDefaultRule{
				Domain: internalDomains,
			},
			RuleAction: option.RuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.RouteActionOptions{
					Outbound: OutboundDirectTag,
				},
			},
		},
	})
}

func appendBundledRUDestinationRouting(
	dnsRules *[]option.DefaultDNSRule,
	routeRules *[]option.Rule,
	ruleSets *[]option.RuleSet,
	hopt *HiddifyOptions,
) {
	*ruleSets = append(
		*ruleSets,
		option.RuleSet{
			Type:   C.RuleSetTypeLocal,
			Tag:    BundledRUDomainsRuleSetTag,
			Format: C.RuleSetFormatBinary,
			LocalOptions: option.LocalRuleSet{
				Path: BundledRUDomainsRuleSetPath,
			},
		},
		option.RuleSet{
			Type:   C.RuleSetTypeLocal,
			Tag:    BundledRUIPRuleSetTag,
			Format: C.RuleSetFormatBinary,
			LocalOptions: option.LocalRuleSet{
				Path: BundledRUIPRuleSetPath,
			},
		},
	)

	ruDNSServer, ruDNSStrategy := ruDestinationDNSPolicy(hopt)
	*dnsRules = append(*dnsRules, option.DefaultDNSRule{
		RawDefaultDNSRule: option.RawDefaultDNSRule{
			RuleSet: []string{BundledRUDomainsRuleSetTag},
		},
		DNSRuleAction: option.DNSRuleAction{
			Action: C.RuleActionTypeRoute,
			RouteOptions: option.DNSRouteActionOptions{
				Server:         ruDNSServer,
				Strategy:       ruDNSStrategy,
				RewriteTTL:     &DEFAULT_DNS_TTL,
				BypassIfFailed: true,
			},
		},
	})
	*routeRules = append(*routeRules, option.Rule{
		Type: C.RuleTypeDefault,
		DefaultOptions: option.DefaultRule{
			RawDefaultRule: option.RawDefaultRule{
				RuleSet: []string{BundledRUDomainsRuleSetTag},
			},
			RuleAction: option.RuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.RouteActionOptions{
					Outbound: OutboundDirectTag,
				},
			},
		},
	})
	*routeRules = append(*routeRules, option.Rule{
		Type: C.RuleTypeDefault,
		DefaultOptions: option.DefaultRule{
			RawDefaultRule: option.RawDefaultRule{
				RuleSet: []string{BundledRUIPRuleSetTag},
			},
			RuleAction: option.RuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.RouteActionOptions{
					Outbound: OutboundDirectTag,
				},
			},
		},
	})
}

func appendRUServiceRoutingPolicy(
	dnsRules *[]option.DefaultDNSRule,
	routeRules *[]option.Rule,
	ruleSets *[]option.RuleSet,
	hopt *HiddifyOptions,
	policy ruServiceRoutingPolicy,
) {
	*ruleSets = append(*ruleSets, option.RuleSet{
		Type: C.RuleSetTypeInline,
		Tag:  policy.ruleSetTag,
		InlineOptions: option.PlainRuleSet{
			Rules: []option.HeadlessRule{
				{
					Type: C.RuleTypeDefault,
					DefaultOptions: option.DefaultHeadlessRule{
						DomainSuffix: policy.domainSuffixes,
					},
				},
			},
		},
	})

	dnsServer := DNSMultiRemoteTag
	dnsStrategy := hopt.RemoteDnsDomainStrategy
	outbound := OutboundMainDetour
	if policy.direct {
		dnsServer, dnsStrategy = ruDestinationDNSPolicy(hopt)
		outbound = OutboundDirectTag
	}
	*dnsRules = append(*dnsRules, option.DefaultDNSRule{
		RawDefaultDNSRule: option.RawDefaultDNSRule{
			RuleSet: []string{policy.ruleSetTag},
		},
		DNSRuleAction: option.DNSRuleAction{
			Action: C.RuleActionTypeRoute,
			RouteOptions: option.DNSRouteActionOptions{
				Server:         dnsServer,
				Strategy:       dnsStrategy,
				RewriteTTL:     &DEFAULT_DNS_TTL,
				BypassIfFailed: true,
			},
		},
	})
	*routeRules = append(*routeRules, option.Rule{
		Type: C.RuleTypeDefault,
		DefaultOptions: option.DefaultRule{
			RawDefaultRule: option.RawDefaultRule{
				RuleSet: []string{policy.ruleSetTag},
			},
			RuleAction: option.RuleAction{
				Action: C.RuleActionTypeRoute,
				RouteOptions: option.RouteActionOptions{
					Outbound: outbound,
				},
			},
		},
	})
}

func ruDestinationDNSPolicy(hopt *HiddifyOptions) (string, option.DomainStrategy) {
	var strategy option.DomainStrategy
	if ruRemoteDNSBaseline {
		strategy = hopt.RemoteDnsDomainStrategy
	} else {
		strategy = hopt.DirectDnsDomainStrategy
	}
	switch hopt.IPv6Mode {
	case option.DomainStrategy(C.DomainStrategyIPv4Only),
		option.DomainStrategy(C.DomainStrategyIPv6Only):
		strategy = hopt.IPv6Mode
	}
	if ruRemoteDNSBaseline {
		return DNSMultiRemoteTag, strategy
	}
	return DNSMultiDirectTag, strategy
}

func patchHiddifyWarpFromConfig(out *option.Outbound, opt HiddifyOptions) *option.Outbound {
	if out.Type == C.TypePsiphon {
		return out
	}
	if opt.Warp.EnableWarp && opt.Warp.Mode == "proxy_over_warp" {
		if opts, ok := out.Options.(option.DialerOptionsWrapper); ok {
			dialer := opts.TakeDialerOptions()
			dialer.Detour = WARPConfigTag
			opts.ReplaceDialerOptions(dialer)
		}
	}
	return out
}

var (
	ipMaps      = map[string][]string{}
	ipMapsMutex sync.Mutex
)

func getIPs(domains ...string) []string {
	var wg sync.WaitGroup
	resChan := make(chan string, len(domains)*10) // Collect both IPv4 and IPv6
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()

	for _, d := range domains {
		wg.Add(1)
		go func(domain string) {
			defer wg.Done()
			ips, err := net.DefaultResolver.LookupIP(ctx, "ip", domain)
			if err != nil {
				return
			}
			for _, ip := range ips {
				ipStr := ip.String()
				if !isBlockedIP(ipStr) {
					resChan <- ipStr
				}
			}
		}(d)
	}

	go func() {
		wg.Wait()
		close(resChan)
	}()

	var res []string
	for ip := range resChan {
		res = append(res, ip)
	}
	if len(res) == 0 && ipMaps[domains[0]] != nil {
		return ipMaps[domains[0]]
	}
	ipMapsMutex.Lock()
	ipMaps[domains[0]] = res
	ipMapsMutex.Unlock()

	return res
}

func isBlockedDomain(domain string) bool {
	if strings.HasPrefix("full:", domain) {
		return false
	}
	if strings.Contains(domain, "instagram") || strings.Contains(domain, "facebook") || strings.Contains(domain, "telegram") || strings.Contains(domain, "t.me") {
		return true
	}
	ips := getIPs(domain)
	if len(ips) == 0 {
		// fmt.Println(err)
		return true
	}

	// // Print the IP addresses associated with the domain
	// fmt.Printf("IP addresses for %s:\n", domain)
	// for _, ip := range ips {
	// 	if isBlockedIP(ip) {
	// 		return true
	// 	}
	// }
	return false
}

func isBlockedIP(ip string) bool {
	if strings.HasPrefix(ip, "10.") || strings.HasPrefix(ip, "2001:4188:2:600:10") {
		return true
	}
	return false
}

func removeDuplicateStr(strSlice []string) []string {
	allKeys := make(map[string]bool)
	list := []string{}
	for _, item := range strSlice {
		if _, value := allKeys[item]; !value {
			allKeys[item] = true
			list = append(list, item)
		}
	}
	return list
}

func generateRandomString(length int) string {
	// Determine the number of bytes needed
	bytesNeeded := (length*6 + 7) / 8

	// Generate random bytes
	randomBytes := make([]byte, bytesNeeded)
	_, err := rand.Read(randomBytes)
	if err != nil {
		return "hiddify"
	}

	// Encode random bytes to base64
	randomString := base64.URLEncoding.EncodeToString(randomBytes)

	// Trim padding characters and return the string
	return randomString[:length]
}
