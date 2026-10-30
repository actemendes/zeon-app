import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:zeon/core/model/region.dart';
import 'package:zeon/core/preferences/actions_at_closing.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/core/utils/preferences_utils.dart';
import 'package:zeon/features/per_app_proxy/model/per_app_proxy_mode.dart';
import 'package:zeon/features/site_routing/model/site_routing_mode.dart';
import 'package:zeon/utils/platform_utils.dart';

part 'general_preferences.g.dart';

bool _debugIntroPage = false;
const _defaultWindowSize = Size(868, 668);

abstract class Preferences {
  static final settingsHelpLearned = PreferencesNotifier.create<bool, bool>("settings_help_learned", false);

  static final autoSelectionSettingsHintSeen = PreferencesNotifier.create<bool, bool>(
    "auto_selection_settings_hint_seen",
    false,
  );

  static final lowPowerMode = PreferencesNotifier.create<bool, bool>("low_power_mode", false);

  static final introCompleted = PreferencesNotifier.create(
    "intro_completed",
    false,
    overrideValue: _debugIntroPage && kDebugMode ? false : null,
  );

  // Null means that auto selection has not been performed yet.
  static final autoAppsSelectionRegion = PreferencesNotifier.create<Region?, String?>(
    "auto_apps_selection_region",
    null,
    mapFrom: (value) => value == null || value.isEmpty ? null : Region.values.byName(value),
    mapTo: (value) => value == null ? '' : value.name,
  );

  static final autoAppsSelectionUpdateInterval = PreferencesNotifier.create<double, double>(
    "auto_apps_selection_update_interval",
    1.0,
  );

  static final autoAppsSelectionLastUpdate = PreferencesNotifier.create<DateTime?, String?>(
    "auto_apps_selection_last_update",
    null,
    mapFrom: (value) => value == null ? null : DateTime.tryParse(value),
    mapTo: (value) => value?.toIso8601String(),
  );

  static final includeApps = PreferencesNotifier.create<List<String>, List<String>>(
    "per_app_proxy_include_list",
    <String>[],
  );

  static final excludeApps = PreferencesNotifier.create<List<String>, List<String>>(
    "per_app_proxy_exclude_list",
    <String>[],
  );

  static final desktopCustomApps = PreferencesNotifier.create<List<String>, List<String>>(
    "desktop_custom_apps_list",
    <String>[],
  );

  static final includeSites = PreferencesNotifier.create<List<String>, List<String>>(
    "site_routing_include_list",
    <String>[],
  );

  static final excludeSites = PreferencesNotifier.create<List<String>, List<String>>(
    "site_routing_exclude_list",
    <String>[],
  );

  static final windowMaximized = PreferencesNotifier.create<bool, bool>("window_maximized", false);

  static final windowPosition = PreferencesNotifier.create<Offset?, String?>(
    "window_position",
    null,
    mapFrom: (value) {
      if (value == null) return null;
      final list = value.split(',').map((e) => double.tryParse(e)).toList();
      return Offset(list[0]!, list[1]!);
    },
    mapTo: (value) {
      if (value == null) return null;
      return "${value.dx},${value.dy}";
    },
  );

  static final windowSize = PreferencesNotifier.create<Size, String>(
    "window_size",
    _defaultWindowSize,
    mapFrom: (value) {
      final list = value.split(',').map((e) => double.tryParse(e)).toList();
      return Size(list[0]!, list[1]!);
    },
    mapTo: (value) => "${value.width},${value.height}",
  );

  static final silentStart = PreferencesNotifier.create<bool, bool>("silent_start", false);

  static final disableMemoryLimit = PreferencesNotifier.create<bool, bool>(
    "disable_memory_limit",
    // disable memory limit on desktop by default
    PlatformUtils.isDesktop,
  );

  static final perAppProxyMode = PreferencesNotifier.create<PerAppProxyMode, String>(
    "per_app_proxy_mode",
    PerAppProxyMode.off,
    mapFrom: PerAppProxyMode.values.byName,
    mapTo: (value) => value.name,
  );

  static final siteRoutingMode = PreferencesNotifier.create<SiteRoutingMode, String>(
    "site_routing_mode",
    SiteRoutingMode.off,
    mapFrom: SiteRoutingMode.fromName,
    mapTo: (value) => value.name,
  );

  static final markNewProfileActive = PreferencesNotifier.create<bool, bool>("mark_new_profile_active", true);

  static final dynamicNotification = PreferencesNotifier.create<bool, bool>("dynamic_notification", true);

  static final remoteNotifications = PreferencesNotifier.create<bool, bool>("remote_notifications", true);

  static final promotionNotifications = PreferencesNotifier.create<bool, bool>("promotion_notifications", true);

  static final autoCheckIp = PreferencesNotifier.create<bool, bool>("auto_check_ip", true, overrideValue: true);

  static final startedByUser = PreferencesNotifier.create<bool, bool>("started_by_user", false);

  static final storeReviewedByUser = PreferencesNotifier.create<bool, bool>("store_reviewed_by_user", false);

  static final actionAtClose = PreferencesNotifier.create<ActionsAtClosing, String>(
    "action_at_close",
    ActionsAtClosing.ask,
    mapFrom: ActionsAtClosing.values.byName,
    mapTo: (value) => value.name,
  );
}

@Riverpod(keepAlive: true)
class DebugModeNotifier extends _$DebugModeNotifier {
  late final _pref = PreferencesEntry(
    preferences: ref.watch(sharedPreferencesProvider).requireValue,
    key: "debug_mode",
    defaultValue: false,
  );

  @override
  bool build() => false;

  Future<void> update(bool value) {
    state = false;
    return _pref.write(false);
  }
}
