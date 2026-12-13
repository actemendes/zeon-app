import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/localization/locale_preferences.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/core/theme/theme_preferences.dart';
import 'package:zeon/features/auto_start/notifier/auto_start_notifier.dart';
import 'package:zeon/features/route_rules/notifier/rules_notifier.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';

enum RecentSettingsSection {
  routing(
    routeName: 'routeOptions',
    icon: Icons.route_rounded,
  ),
  tlsTricks(
    routeName: 'tlsTricks',
    icon: Icons.content_cut_rounded,
  ),
  general(
    routeName: 'general',
    icon: Icons.layers_rounded,
  ),
  inbound(
    routeName: 'inboundOptions',
    icon: Icons.input_rounded,
  ),
  dns(
    routeName: 'dnsOptions',
    icon: Icons.dns_rounded,
  ),
  warp(
    routeName: 'warpOptions',
    icon: Icons.security_rounded,
  );

  const RecentSettingsSection({
    required this.routeName,
    required this.icon,
  });

  final String routeName;
  final IconData icon;

  String title(TranslationsEn t) => switch (this) {
    RecentSettingsSection.routing => t.pages.settings.routing.title,
    RecentSettingsSection.tlsTricks => t.pages.settings.tlsTricks.title,
    RecentSettingsSection.general => t.pages.settings.general.title,
    RecentSettingsSection.inbound => t.pages.settings.inbound.title,
    RecentSettingsSection.dns => t.pages.settings.dns.title,
    RecentSettingsSection.warp => t.pages.settings.warp.title,
  };
}

final recentSettingsNotifierProvider =
    NotifierProvider<RecentSettingsNotifier, RecentSettingsSection?>(RecentSettingsNotifier.new);

class RecentSettingsNotifier extends Notifier<RecentSettingsSection?> {
  @override
  RecentSettingsSection? build() {
    _listenToSettings();
    return null;
  }

  void record(RecentSettingsSection section) {
    if (state != section) {
      state = section;
    }
  }

  void clear() {
    if (state != null) {
      state = null;
    }
  }

  void _listenToSettings() {
    // 1. Routing
    void onRouting(Object? prev, Object? next) {
      if (prev != null && prev != next) {
        state = RecentSettingsSection.routing;
      }
    }

    ref.listen(Preferences.perAppProxyMode, onRouting);
    ref.listen(Preferences.includeApps, onRouting);
    ref.listen(Preferences.excludeApps, onRouting);
    ref.listen(Preferences.siteRoutingMode, onRouting);
    ref.listen(Preferences.includeSites, onRouting);
    ref.listen(Preferences.excludeSites, onRouting);
    ref.listen(ConfigOptions.region, onRouting);
    ref.listen(rulesNotifierProvider, (prev, next) {
      if (prev != null) state = RecentSettingsSection.routing;
    });

    // 2. TLS Tricks
    void onTls(Object? prev, Object? next) {
      if (prev != null && prev != next) {
        state = RecentSettingsSection.tlsTricks;
      }
    }

    ref.listen(ConfigOptions.enableTlsFragment, onTls);
    ref.listen(ConfigOptions.fragmentPackets, onTls);
    ref.listen(ConfigOptions.tlsFragmentSize, onTls);
    ref.listen(ConfigOptions.tlsFragmentSleep, onTls);
    ref.listen(ConfigOptions.enableTlsMixedSniCase, onTls);
    ref.listen(ConfigOptions.enableTlsPadding, onTls);

    // 3. General
    void onGeneral(Object? prev, Object? next) {
      if (prev != null && prev != next) {
        state = RecentSettingsSection.general;
      }
    }

    ref.listen(localePreferencesProvider, onGeneral);
    // A calendar rollover is not a settings edit.
    ref.listen(themeSelectionProvider, onGeneral);
    ref.listen(Preferences.silentStart, onGeneral);
    ref.listen(Preferences.remoteNotifications, onGeneral);
    ref.listen(Preferences.dynamicNotification, onGeneral);
    ref.listen(Preferences.lowPowerMode, onGeneral);
    ref.listen(autoStartNotifierProvider, (prev, next) {
      if (prev != null && prev.valueOrNull != next.valueOrNull) {
        state = RecentSettingsSection.general;
      }
    });

    // 4. Inbound
    void onInbound(Object? prev, Object? next) {
      if (prev != null && prev != next) {
        state = RecentSettingsSection.inbound;
      }
    }

    ref.listen(ConfigOptions.serviceMode, onInbound);
    ref.listen(ConfigOptions.mixedPort, onInbound);
    ref.listen(ConfigOptions.strictRoute, onInbound);
    ref.listen(ConfigOptions.tunImplementation, onInbound);
    ref.listen(ConfigOptions.tproxyPort, onInbound);
    ref.listen(ConfigOptions.redirectPort, onInbound);

    // 5. DNS
    void onDns(Object? prev, Object? next) {
      if (prev != null && prev != next) {
        state = RecentSettingsSection.dns;
      }
    }

    ref.listen(ConfigOptions.directDnsAddress, onDns);
    ref.listen(ConfigOptions.remoteDnsAddress, onDns);
    ref.listen(ConfigOptions.enableFakeDns, onDns);
    ref.listen(ConfigOptions.directDnsDomainStrategy, onDns);
    ref.listen(ConfigOptions.remoteDnsDomainStrategy, onDns);

    // 6. WARP
    void onWarp(Object? prev, Object? next) {
      if (prev != null && prev != next) {
        state = RecentSettingsSection.warp;
      }
    }

    ref.listen(ConfigOptions.enableWarp, onWarp);
    ref.listen(ConfigOptions.warpDetourMode, onWarp);
  }
}
