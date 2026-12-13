import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/core/router/go_router/go_router_notifier.dart';
import 'package:zeon/core/theme/app_color_tokens.dart';
import 'package:zeon/core/theme/app_theme.dart';
import 'package:zeon/core/theme/app_theme_mode.dart';
import 'package:zeon/core/theme/theme_extensions.dart';
import 'package:zeon/core/theme/theme_preferences.dart';
import 'package:zeon/features/bootstrap/widget/bootstrap_splash_screen.dart';
import 'package:zeon/features/common/general_pref_tiles.dart';
import 'package:zeon/gen/translations_ru.g.dart';

void main() {
  test('theme selection survives a new provider container, including legacy black', () async {
    for (final (stored, expected) in [
      (null, AppThemeMode.system),
      ('system', AppThemeMode.system),
      ('light', AppThemeMode.light),
      ('dark', AppThemeMode.dark),
      ('amoled', AppThemeMode.amoled),
      ('black', AppThemeMode.amoled),
      ('invalid', AppThemeMode.system),
    ]) {
      SharedPreferences.setMockInitialValues({if (stored != null) 'theme_mode': stored});
      final prefs = await SharedPreferences.getInstance();
      final container = await themeContainer(prefs);
      expect(container.read(themePreferencesProvider), expected);
      for (final choice in AppThemeMode.values) {
        final previousBase = prefs.getString('theme_mode');
        await container.read(themePreferencesProvider.notifier).changeThemeMode(choice);
        if (choice == AppThemeMode.newYear) {
          expect(prefs.getString('theme_mode'), previousBase);
        } else {
          expect(prefs.getString('theme_mode'), choice.name);
        }
        final restarted = await themeContainer(prefs);
        expect(restarted.read(themePreferencesProvider), choice);
        restarted.dispose();
      }
      container.dispose();
    }
  });

  testWidgets('both local midnights switch a running app without editing preferences', (tester) async {
    for (final (boundary, before, after) in [
      (DateTime(2026, 12, 15), AppThemeMode.light, AppThemeMode.newYear),
      (DateTime(2027, 1, 14), AppThemeMode.newYear, AppThemeMode.light),
    ]) {
      var now = boundary.subtract(const Duration(seconds: 1));
      SharedPreferences.setMockInitialValues({'theme_mode': 'light'});
      final prefs = await SharedPreferences.getInstance();
      final container = await themeContainer(prefs, now: () => now);
      final changes = <AppThemeMode>[];
      container.listen(themePreferencesProvider, (_, value) => changes.add(value));
      expect(container.read(themePreferencesProvider), before);
      expect(readThemeSelection(prefs).resolve(now), before);
      now = boundary;
      await tester.pump(const Duration(seconds: 1));
      expect(container.read(themePreferencesProvider), after);
      expect(changes, [after]);
      expect(readThemeSelection(prefs).resolve(now), after);
      expect(prefs.getKeys(), {'theme_mode'});
      expect(prefs.getString('theme_mode'), 'light');
      container.dispose();
    }
  });

  testWidgets('a returning listener sees the new season after a pause', (tester) async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
    final prefs = await SharedPreferences.getInstance();
    var now = DateTime(2026, 12, 14);
    final container = await themeContainer(prefs, now: () => now);
    final listener = container.listen(themePreferencesProvider, (_, _) {});
    expect(listener.read(), AppThemeMode.dark);
    listener.close();
    now = DateTime(2026, 12, 25);
    final resumed = container.listen(themePreferencesProvider, (_, _) {});
    await tester.pump(Duration.zero);
    expect(resumed.read(), AppThemeMode.newYear);
    now = DateTime(2027, 1, 14);
    container.invalidate(themePreferencesProvider);
    await tester.pump(Duration.zero);
    expect(resumed.read(), AppThemeMode.dark);
    container.dispose();
  });

  test('manual opt-out survives restart and expires next season, even for the same base', () async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
    final prefs = await SharedPreferences.getInstance();
    var now = DateTime(2026, 12, 15);
    final container = await themeContainer(prefs, now: () => now);
    addTearDown(container.dispose);
    expect(container.read(themePreferencesProvider), AppThemeMode.newYear);
    await container.read(themePreferencesProvider.notifier).changeThemeMode(AppThemeMode.dark);
    expect(container.read(themePreferencesProvider), AppThemeMode.dark);
    now = DateTime(2027, 1, 13, 23, 59);
    final next = await themeContainer(prefs, now: () => now);
    addTearDown(next.dispose);
    expect(next.read(themePreferencesProvider), AppThemeMode.dark);
    now = DateTime(2027, 12, 15);
    next.invalidate(themePreferencesProvider);
    expect(next.read(themePreferencesProvider), AppThemeMode.newYear);
    await next.read(themePreferencesProvider.notifier).changeThemeMode(AppThemeMode.system);
    expect(next.read(themePreferencesProvider), AppThemeMode.system);
    await next.read(themePreferencesProvider.notifier).changeThemeMode(AppThemeMode.newYear);
    expect(next.read(themePreferencesProvider), AppThemeMode.newYear);
    expect(readThemeSelection(prefs).resolve(DateTime(2028, 1, 14)), AppThemeMode.system);
  });

  test('manual New Year after cutoff is available until the next January 14', () async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'black'});
    final prefs = await SharedPreferences.getInstance();
    var now = DateTime(2027, 1, 14);
    final container = await themeContainer(prefs, now: () => now);
    addTearDown(container.dispose);
    expect(container.read(themePreferencesProvider), AppThemeMode.amoled);
    await container.read(themePreferencesProvider.notifier).changeThemeMode(AppThemeMode.newYear);
    expect(container.read(themePreferencesProvider), AppThemeMode.newYear);
    for (final date in [DateTime(2027, 1, 14), DateTime(2027, 6), DateTime(2028, 1, 13)]) {
      expect(readThemeSelection(prefs).resolve(date), AppThemeMode.newYear);
    }
    now = DateTime(2028, 1, 14);
    container.invalidate(themePreferencesProvider);
    expect(container.read(themePreferencesProvider), AppThemeMode.amoled);
    expect(prefs.getString('theme_mode'), 'black');
    await container.read(themePreferencesProvider.notifier).changeThemeMode(AppThemeMode.newYear);
    await container.read(themePreferencesProvider.notifier).changeThemeMode(AppThemeMode.light);
    expect(container.read(themePreferencesProvider), AppThemeMode.light);
    expect(readThemeSelection(prefs).resolve(DateTime(2028, 12, 15)), AppThemeMode.newYear);
  });

  testWidgets('picker selects all modes; system follows OS light and Graphite', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = await themeContainer(prefs);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    final router = GoRouter(
      navigatorKey: rootNavKey,
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => const Scaffold(body: ThemeModePrefTile()),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) {
            final mode = ref.watch(themePreferencesProvider);
            final theme = AppTheme(mode, 'Montserrat');
            return MaterialApp.router(
              routerConfig: router,
              themeMode: mode.flutterThemeMode,
              theme: theme.lightTheme(null),
              darkTheme: theme.darkTheme(null),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    Color surface() => Theme.of(tester.element(find.byType(ThemeModePrefTile))).colorScheme.surface;
    expect(surface(), AppColorTokens.darkBackground);

    for (final (label, mode, background) in [
      ('AMOLED', AppThemeMode.amoled, AppColorTokens.amoledBackground),
      ('Графит', AppThemeMode.dark, AppColorTokens.darkBackground),
      ('Новый год', AppThemeMode.newYear, AppColorTokens.darkBackground),
      ('Светлая', AppThemeMode.light, AppColorTokens.lightBackground),
      ('Системная', AppThemeMode.system, AppColorTokens.darkBackground),
    ]) {
      await tester.tap(find.byType(ThemeModePrefTile));
      await tester.pumpAndSettle();
      for (final option in ['Системная', 'Светлая', 'Графит', 'AMOLED', 'Новый год']) {
        expect(find.text(option), findsWidgets);
      }
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      expect(container.read(themePreferencesProvider), mode);
      expect(surface(), background);
    }
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(surface(), AppColorTokens.lightBackground);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    expect(surface(), AppColorTokens.darkBackground);
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  });

  testWidgets('splash uses the same explicit and system backgrounds as the app', (tester) async {
    for (final mode in AppThemeMode.values) {
      for (final brightness in Brightness.values) {
        final theme = AppTheme(mode, 'Montserrat');
        final dark =
            mode.flutterThemeMode == ThemeMode.dark || (mode == AppThemeMode.system && brightness == Brightness.dark);
        final expected = dark ? theme.darkTheme(null) : theme.lightTheme(null);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(platformBrightness: brightness),
              child: BootstrapSplashScreen(themeMode: mode),
            ),
          ),
        );
        final color = tester
            .widget<ColoredBox>(
              find.descendant(of: find.byType(BootstrapSplashScreen), matching: find.byType(ColoredBox)).first,
            )
            .color;
        expect(color, expected.colorScheme.surface);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 500));
      }
    }
  });

  test('AMOLED preserves original black palette and Graphite uses the approved accents', () {
    final amoled = AppTheme(AppThemeMode.amoled, 'Montserrat').darkTheme(null);
    final graphite = AppTheme(AppThemeMode.dark, 'Montserrat').darkTheme(null);
    expect(amoled.colorScheme.surface, const Color(0xFF000000));
    expect(amoled.navigationBarTheme.backgroundColor, const Color(0xFF1A1B1F));
    expect(amoled.navigationBarTheme.indicatorColor, const Color(0xFF333333));
    expect(amoled.extension<HomeVisualTheme>()!.idleOpacity, .45);
    expect(graphite.extension<HomeVisualTheme>()!.idleOpacity, .65);
    expect(graphite.colorScheme.surfaceContainerHigh, AppColorTokens.darkSurfaceAlt);
    expect(amoled.colorScheme.surfaceContainerHigh, AppColorTokens.amoledBackground);
    final selected = {WidgetState.selected};
    expect(graphite.navigationBarTheme.indicatorColor, const Color(0xFF3CE74F));
    expect(graphite.navigationBarTheme.iconTheme!.resolve(selected)!.color, const Color(0xFF1A1B1F));
    expect(graphite.navigationBarTheme.labelTextStyle!.resolve(selected)!.color, const Color(0xFF3CE74F));
    expect(
      graphite.navigationRailTheme.selectedIconTheme!.color,
      graphite.navigationBarTheme.iconTheme!.resolve(selected)!.color,
    );
    for (final mode in AppThemeMode.values) {
      final theme = AppTheme(mode, 'Montserrat');
      for (final systemDark in [true, false]) {
        final dark =
            mode == AppThemeMode.dark ||
            mode == AppThemeMode.newYear ||
            mode == AppThemeMode.amoled ||
            (mode == AppThemeMode.system && systemDark);
        final material = dark ? theme.darkTheme(null) : theme.lightTheme(null);
        expect(
          theme.cupertinoThemeData(systemDark, null, null).scaffoldBackgroundColor,
          material.scaffoldBackgroundColor,
        );
      }
    }
  });
}

Future<ProviderContainer> themeContainer(SharedPreferences prefs, {DateTime Function()? now}) async {
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWith((ref) => prefs),
      themeClockProvider.overrideWithValue(now ?? () => DateTime(2026, 6)),
      translationsProvider.overrideWith((ref) => TranslationsRu()),
    ],
  );
  await container.read(sharedPreferencesProvider.future);
  await container.read(translationsProvider.future);
  return container;
}
