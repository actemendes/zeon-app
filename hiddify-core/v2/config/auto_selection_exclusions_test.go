package config

import (
	"reflect"
	"strings"
	"testing"

	"github.com/sagernet/sing-box/option"
)

const autoSelectionFixture = `{"outbounds":[
	{"type":"direct","tag":"🇷🇺 Россия | БЫСТРЫЙ | 1"},
	{"type":"direct","tag":"🇷🇺 Россия | СВЯЗЬ | 2"},
	{"type":"direct","tag":"🇩🇪 Германия | БЫСТРЫЙ | 3"},
	{"type":"direct","tag":"🇳🇱 Нидерланды | 4"}
]}`

func TestAutoSelectionExclusionsFilterOnlySyntheticGroups(t *testing.T) {
	for _, tc := range []struct {
		name         string
		groups       []string
		exact        []string
		wantAuto     []string
		wantSelected string
	}{
		{
			name:     "baseline",
			wantAuto: []string{"🇷🇺 Россия | БЫСТРЫЙ | 1", "🇷🇺 Россия | СВЯЗЬ | 2", "🇩🇪 Германия | БЫСТРЫЙ | 3", "🇳🇱 Нидерланды | 4"},
		},
		{
			name:         "manual excluded preferred remains selected",
			exact:        []string{"🇷🇺 Россия | СВЯЗЬ | 2"},
			wantAuto:     []string{"🇷🇺 Россия | БЫСТРЫЙ | 1", "🇩🇪 Германия | БЫСТРЫЙ | 3", "🇳🇱 Нидерланды | 4"},
			wantSelected: "🇷🇺 Россия | СВЯЗЬ | 2",
		},
		{
			name:     "country group matches current and future servers",
			groups:   []string{"country:RU"},
			wantAuto: []string{"🇩🇪 Германия | БЫСТРЫЙ | 3", "🇳🇱 Нидерланды | 4"},
		},
		{
			name:     "kind group is case insensitive",
			groups:   []string{"kind:fast"},
			exact:    []string{"unused"},
			wantAuto: []string{"🇷🇺 Россия | СВЯЗЬ | 2", "🇳🇱 Нидерланды | 4"},
		},
		{
			name:     "kind bypass",
			groups:   []string{"kind:bypass"},
			wantAuto: []string{"🇷🇺 Россия | БЫСТРЫЙ | 1", "🇩🇪 Германия | БЫСТРЫЙ | 3", "🇳🇱 Нидерланды | 4"},
		},
		{
			name:     "intersections form a union",
			groups:   []string{"country:ru", "kind:fast"},
			wantAuto: []string{"🇳🇱 Нидерланды | 4"},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			opts := DefaultHiddifyOptions()
			opts.AutoSelectExcludedGroups = tc.groups
			opts.AutoSelectExcludedTags = tc.exact
			if tc.wantSelected != "" {
				opts.PreferredSelectorOutbound = tc.wantSelected
			}
			built, err := BuildConfig(testConfigContext(), opts, &ReadOptions{Content: autoSelectionFixture})
			if err != nil {
				t.Fatal(err)
			}
			var selector *option.SelectorOutboundOptions
			for _, outbound := range built.Outbounds {
				switch outbound.Tag {
				case OutboundSelectTag:
					selector = outbound.Options.(*option.SelectorOutboundOptions)
				case OutboundRoundRobinTag, OutboundURLTestTag:
					balancer := outbound.Options.(*option.BalancerOutboundOptions)
					if !reflect.DeepEqual([]string(balancer.Outbounds), tc.wantAuto) {
						t.Fatalf("%s automatic pool = %v, want %v", outbound.Tag, balancer.Outbounds, tc.wantAuto)
					}
				}
			}
			if selector == nil {
				t.Fatal("generated selector missing")
			}
			if len(selector.Outbounds) != 6 {
				t.Fatalf("manual selector must retain all four leaves and two auto groups: %v", selector.Outbounds)
			}
			if tc.wantSelected != "" && selector.Default != tc.wantSelected {
				t.Fatalf("manual preferred selection = %q, want %q", selector.Default, tc.wantSelected)
			}
		})
	}
}

func TestAutoSelectionExclusionsRejectEmptyPool(t *testing.T) {
	opts := DefaultHiddifyOptions()
	opts.AutoSelectExcludedGroups = []string{"country:ru", "country:de", "country:nl"}
	_, err := BuildConfig(testConfigContext(), opts, &ReadOptions{Content: autoSelectionFixture})
	if err == nil || !strings.Contains(err.Error(), "keep at least one server") {
		t.Fatalf("empty automatic pool error = %v", err)
	}
}

func TestAutoSelectionKindRecognizesBackendMarkers(t *testing.T) {
	for _, tc := range []struct{ tag, want string }{
		{"🇫🇮 Finland | быстрый ⚡ | 1", "fast"},
		{"🇫🇮 Finland | связь 📱 | 2", "bypass"},
		{"🏳️Неизвестно | СВЯЗЬ📱 3", "bypass"},
		{"🇩🇪 Германия | БЫСТРЫЙ⚡ 2", "fast"},
		{"🇫🇮 Finland | other | 3", ""},
		{"🇫🇮 Finland", ""},
	} {
		if got := autoSelectKindFromTag(tc.tag); got != tc.want {
			t.Errorf("autoSelectKindFromTag(%q) = %q, want %q", tc.tag, got, tc.want)
		}
	}
}
