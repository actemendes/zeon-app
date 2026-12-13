import 'dart:async';

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/core/theme/app_theme_mode.dart';

part 'theme_preferences.g.dart';

const _baseKey = 'theme_mode';
const _seasonKey = 'new_year_override';

/// A seasonal overlay never replaces the user's normal theme, even when
/// the app is not running on either boundary. All dates are local.
typedef ThemeSelection = ({AppThemeMode base, String? seasonalChoice});

ThemeSelection readThemeSelection(SharedPreferences prefs) {
  final mode = AppThemeMode.fromStored(prefs.getString(_baseKey));
  return (base: mode == AppThemeMode.newYear ? AppThemeMode.system : mode, seasonalChoice: prefs.getString(_seasonKey));
}

bool _inSeason(DateTime now) => (now.month == 12 && now.day >= 15) || (now.month == 1 && now.day < 14);

int _nextCutoffYear(DateTime now) => now.month == 1 && now.day < 14 ? now.year : now.year + 1;

extension ThemeSchedule on ThemeSelection {
  AppThemeMode resolve(DateTime now) {
    final cutoff = _nextCutoffYear(now);
    if (seasonalChoice == 'on:$cutoff') return AppThemeMode.newYear;
    if (_inSeason(now) && seasonalChoice != 'off:$cutoff') return AppThemeMode.newYear;
    return base;
  }
}

final themeClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);
final themeSelectionProvider = Provider<ThemeSelection>(
  (ref) => readThemeSelection(ref.watch(sharedPreferencesProvider).requireValue),
);

@Riverpod(keepAlive: true)
class ThemePreferences extends _$ThemePreferences {
  @override
  AppThemeMode build() {
    final now = ref.watch(themeClockProvider)();
    // Local midnight can be less or more than 24 hours away. Resuming the
    // app also rechecks the clock after suspension or a time zone change.
    final nextDay = DateTime(now.year, now.month, now.day + 1);
    final timer = Timer(nextDay.difference(now), ref.invalidateSelf);
    ref.onCancel(timer.cancel);
    ref.onResume(ref.invalidateSelf);
    ref.onDispose(timer.cancel);
    return ref.watch(themeSelectionProvider).resolve(now);
  }

  Future<void> changeThemeMode(AppThemeMode value) async {
    final prefs = ref.read(sharedPreferencesProvider).requireValue;
    final now = ref.read(themeClockProvider)();
    final cutoff = _nextCutoffYear(now);
    if (value == AppThemeMode.newYear) {
      await prefs.setString(_seasonKey, 'on:$cutoff');
    } else {
      await Future.wait([
        prefs.setString(_baseKey, value.name),
        if (_inSeason(now))
          prefs.setString(_seasonKey, 'off:$cutoff')
        else if (prefs.containsKey(_seasonKey))
          prefs.remove(_seasonKey),
      ]);
    }
    ref.invalidate(themeSelectionProvider);
  }
}
