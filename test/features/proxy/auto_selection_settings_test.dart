import 'dart:convert';
import 'dart:io';

import 'package:circle_flags/circle_flags.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/core/router/dialog/widgets/zeon_dialog.dart';
import 'package:zeon/features/home/widget/home_premium_access_button.dart';
import 'package:zeon/features/per_app_proxy/model/app_package_info.dart';
import 'package:zeon/features/per_app_proxy/model/per_app_proxy_mode.dart';
import 'package:zeon/features/per_app_proxy/model/pkg_flag.dart';
import 'package:zeon/features/per_app_proxy/overview/per_app_proxy_notifier.dart';
import 'package:zeon/features/per_app_proxy/overview/per_app_proxy_page.dart';
import 'package:zeon/features/proxy/active/ip_widget.dart';
import 'package:zeon/features/proxy/overview/auto_selection_settings.dart';
import 'package:zeon/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:zeon/features/proxy/overview/proxies_overview_page.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';
import 'package:zeon/features/site_routing/model/site_routing_mode.dart';
import 'package:zeon/features/site_routing/overview/site_routing_page.dart';
import 'package:zeon/gen/translations_ru.g.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

import '../ui/approved_interface_test.dart' as ui;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    for (final country in ['AT', 'AR', 'AM', 'BY', 'BR', 'GB', 'DE', 'NL', 'FI', 'FR', 'US', 'JP', 'RU']) {
      final file = File('build/unit_test_assets/packages/circle_flags/assets/svg/${country.toLowerCase()}.svg');
      if (file.existsSync()) {
        final bytes = await SvgStringLoader(file.readAsStringSync()).loadBytes(null);
        await svg.cache.putIfAbsent(CircleFlag(country).loader.cacheKey(null), () => Future.value(bytes));
      }
    }
    for (final entry in jsonDecode(await rootBundle.loadString('FontManifest.json')) as List) {
      final font = entry as Map<String, dynamic>;
      final loader = FontLoader(font['family'] as String);
      for (final asset in font['fonts'] as List) {
        loader.addFont(rootBundle.load((asset as Map<String, dynamic>)['asset'] as String));
      }
      await loader.load();
    }
  });

  test('groups leaves by backend kind and country without technical entries', () {
    final groups = buildAutoSelectionGroups(_fixture().items, TranslationsRu());
    expect(groups.map((group) => group.id), ['kind:fast', 'kind:bypass', 'country:DE', 'country:RU']);
    expect(groups.singleWhere((group) => group.id == 'country:RU').tags, {'ru-fast', 'ru-bypass'});
    expect(groups.singleWhere((group) => group.id == 'kind:fast').tags, {'ru-fast', 'de-fast'});
  });

  test('groups leaves by backend kind when tags contain emojis and numbers', () {
    final group = OutboundGroup(
      tag: 'select',
      selected: 'balance',
      items: [
        OutboundInfo(tag: 'unknown-bypass', tagDisplay: '🏳️Неизвестно | СВЯЗЬ📱 3', type: 'proxy'),
        OutboundInfo(tag: 'de-fast-2', tagDisplay: '🇩🇪 Германия | БЫСТРЫЙ⚡ 2', type: 'proxy'),
      ],
    );
    final groups = buildAutoSelectionGroups(group.items, TranslationsRu());
    expect(groups.singleWhere((g) => g.id == 'kind:bypass').tags, {'unknown-bypass'});
    expect(groups.singleWhere((g) => g.id == 'kind:fast').tags, {'de-fast-2'});
  });

  test('intersecting exclusions form a union and can be enabled again', () {
    final fixture = _fixture();
    final groups = buildAutoSelectionGroups(fixture.items, TranslationsRu());
    final result = resolveAutoSelectionExclusions(
      items: fixture.items,
      groups: groups,
      includedGroupIds: {'country:DE'},
      previousGroups: const [],
      previousOutbounds: const [],
    );
    expect(result.groups, ['country:RU', 'kind:bypass', 'kind:fast']);
    expect(result.outbounds, ['de-fast', 'ru-bypass', 'ru-fast']);
    expect(result.hasAvailableOutbounds, isFalse);

    final restored = resolveAutoSelectionExclusions(
      items: fixture.items,
      groups: groups,
      includedGroupIds: groups.map((group) => group.id).toSet(),
      previousGroups: result.groups,
      previousOutbounds: result.outbounds,
    );
    expect(restored.groups, isEmpty);
    expect(restored.outbounds, isEmpty);
    expect(restored.hasAvailableOutbounds, isTrue);
  });

  test('exclusions survive subscription changes and do not hide unrelated new servers', () {
    final fixture = _fixture();
    final groups = buildAutoSelectionGroups(fixture.items, TranslationsRu());
    final result = resolveAutoSelectionExclusions(
      items: fixture.items,
      groups: groups,
      includedGroupIds: groups.map((group) => group.id).where((id) => id != 'country:RU').toSet(),
      previousGroups: const ['country:FI'],
      previousOutbounds: const ['old-fi'],
    );
    expect(result.groups, containsAll(['country:FI', 'country:RU']));
    expect(result.outbounds, containsAll(['old-fi', 'ru-fast', 'ru-bypass']));
    expect(result.hasAvailableOutbounds, isTrue);
  });

  testWidgets('saves real excluded tags and stable group IDs', (tester) async {
    final container = await ui.pumpPage(tester, const ProxiesOverviewPage(), proxies: _PreviewProxies.new);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('auto_selection_settings')));
    await tester.pumpAndSettle();
    expect(find.byType(AutoSelectionSettingsDialog), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('auto_selection_group_country:RU')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('auto_selection_save')));
    await tester.pumpAndSettle();

    expect(container.read(ConfigOptions.autoSelectExcludedGroups), ['country:RU']);
    expect(container.read(ConfigOptions.autoSelectExcludedOutbounds), ['ru-bypass', 'ru-fast']);
    final core = container.read(ConfigOptions.singboxConfigOptions).toCoreJson();
    expect(core['auto-select-excluded-groups'], ['country:RU']);
    expect(core['auto-select-excluded-outbounds'], ['ru-bypass', 'ru-fast']);
    expect(jsonDecode(await _storedPreference('auto-select-excluded-groups')), ['country:RU']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('does not save an empty automatic pool', (tester) async {
    await ui.pumpPage(tester, const ProxiesOverviewPage(), proxies: _PreviewProxies.new);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('auto_selection_settings')));
    await tester.pumpAndSettle();
    for (final id in ['kind:bypass', 'kind:fast', 'country:DE', 'country:RU']) {
      await tester.tap(find.byKey(ValueKey('auto_selection_group_$id')));
      await tester.pump();
    }
    expect(find.byKey(const ValueKey('auto_selection_empty_pool_error')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('auto_selection_save'))).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancel and save dialog buttons share matching square shapes', (tester) async {
    await ui.pumpPage(tester, const ProxiesOverviewPage(), proxies: _PreviewProxies.new);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('auto_selection_settings')));
    await tester.pumpAndSettle();

    final saveButton = tester.widget<FilledButton>(find.byKey(const ValueKey('auto_selection_save')));
    final saveShape = saveButton.style?.shape?.resolve({}) as RoundedRectangleBorder?;
    expect(saveShape, isNotNull);
    expect(saveShape!.borderRadius, const BorderRadius.all(Radius.circular(14)));

    final cancelButton = find.widgetWithText(TextButton, 'Отмена');
    expect(cancelButton, findsOneWidget);
    final cancelTheme = TextButtonTheme.of(tester.element(cancelButton));
    final cancelShape = cancelTheme.style?.shape?.resolve({}) as RoundedRectangleBorder?;
    expect(cancelShape, isNotNull);
    expect(cancelShape!.borderRadius, const BorderRadius.all(Radius.circular(14)));
  });

  testWidgets('shows the setting hint once and persists it', (tester) async {
    final container = await ui.pumpPage(
      tester,
      const ProxiesOverviewPage(),
      proxies: _PreviewProxies.new,
      initialPreferences: const {},
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('auto_selection_hint_done')), findsOneWidget);
    expect(container.read(Preferences.autoSelectionSettingsHintSeen), isTrue);
    expect((await SharedPreferences.getInstance()).getBool('auto_selection_settings_hint_seen'), isTrue);
    await tester.tap(find.byKey(const ValueKey('auto_selection_hint_done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('auto_selection_hint_done')), findsNothing);
    await tester.pump();
    expect(find.byKey(const ValueKey('auto_selection_hint_done')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final light in [true, false]) {
    testWidgets('renders flags and icons and clips scrollable list between opaque header and footer light=$light', (
      tester,
    ) async {
      await ui.pumpPage(
        tester,
        const ProxiesOverviewPage(),
        proxies: _LongPreviewProxies.new,
        light: light,
      );
      await tester.runAsync(() => vg.waitForPendingDecodes());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('auto_selection_settings')));
      await tester.pumpAndSettle();

      expect(find.byType(AutoSelectionSettingsDialog), findsOneWidget);
      expect(find.byType(IPCountryFlag), findsWidgets);
      expect(find.byIcon(Icons.bolt_rounded), findsOneWidget);
      expect(find.byIcon(Icons.smartphone_rounded), findsOneWidget);
      expect(
        find.descendant(of: find.byType(ZeonDialog), matching: find.byType(ClipRect)),
        findsWidgets,
      );

      final themeName = light ? 'light' : 'dark';
      await ui.capture(tester, 'auto-selection-top-$themeName');

      final dialogScroll = find.descendant(
        of: find.byType(AutoSelectionSettingsDialog),
        matching: find.byType(SingleChildScrollView),
      );
      await tester.drag(dialogScroll, const Offset(0, -180));
      await tester.pumpAndSettle();
      await ui.capture(tester, 'auto-selection-mid-$themeName');

      final lastCountry = find.byKey(const ValueKey('auto_selection_group_country:JP'));
      await tester.ensureVisible(lastCountry);
      await tester.pumpAndSettle();
      await ui.capture(tester, 'auto-selection-bottom-$themeName');

      final saveRect = tester.getRect(find.byKey(const ValueKey('auto_selection_save')));
      final lastCountryRect = tester.getRect(lastCountry);
      expect(lastCountryRect.bottom, lessThanOrEqualTo(saveRect.top));

      await tester.tap(lastCountry);
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  for (final light in [true, false]) {
    testWidgets('site routing list scrolls last website above mobile navbar and FAB light=$light', (tester) async {
      final websites = [for (var i = 1; i <= 12; i++) 'site-$i.example.com'];
      final container = await ui.pumpPage(
        tester,
        const _MobileNavbarPreviewShell(child: SiteRoutingPage()),
        light: light,
      );
      await container.read(Preferences.siteRoutingMode.notifier).update(SiteRoutingMode.include);
      await container.read(Preferences.includeSites.notifier).update(websites);
      await tester.pumpAndSettle();

      final themeName = light ? 'light' : 'dark';
      await ui.capture(tester, 'sites-list-top-$themeName');

      final listScroll = find.descendant(
        of: find.byType(SiteRoutingPage),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      final lastSite = find.text('site-12.example.com');
      await tester.scrollUntilVisible(lastSite, 200, scrollable: listScroll);
      final scrollableState = tester.state<ScrollableState>(listScroll);
      scrollableState.position.jumpTo(scrollableState.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await ui.capture(tester, 'sites-list-bottom-$themeName');

      final navBarRect = tester.getRect(find.byKey(const ValueKey('preview_mobile_navbar')));
      final lastTileRect = tester.getRect(
        find.ancestor(of: lastSite, matching: find.byType(Material)).first,
      );
      expect(lastTileRect.bottom, lessThan(navBarRect.top));
      expect(tester.takeException(), isNull);
    });
  }

  for (final light in [true, false]) {
    testWidgets('per-app proxy list scrolls last app above mobile navbar light=$light', (tester) async {
      final container = await ui.pumpPage(
        tester,
        ProviderScope(
          overrides: [
            perAppProxyProvider(AppProxyMode.include).overrideWith(_FakeSelectedApps.new),
          ],
          child: const _MobileNavbarPreviewShell(child: _TestPerAppProxyPage()),
        ),
        light: light,
      );
      await container.read(Preferences.perAppProxyMode.notifier).update(PerAppProxyMode.include);
      await tester.pump();
      await tester.pumpAndSettle();

      final themeName = light ? 'light' : 'dark';
      await ui.capture(tester, 'apps-list-top-$themeName');

      final listScroll = find.descendant(
        of: find.byType(_TestPerAppProxyPage),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      final lastApp = find.text('App 12');
      await tester.scrollUntilVisible(lastApp, 200, scrollable: listScroll);
      final scrollableState = tester.state<ScrollableState>(listScroll);
      scrollableState.position.jumpTo(scrollableState.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await ui.capture(tester, 'apps-list-bottom-$themeName');

      final navBarRect = tester.getRect(find.byKey(const ValueKey('preview_mobile_navbar')));
      final lastTileRect = tester.getRect(
        find.ancestor(of: lastApp, matching: find.byType(CheckboxListTile)).first,
      );
      expect(lastTileRect.bottom, lessThan(navBarRect.top));
      await tester.tap(lastApp);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}

Future<String> _storedPreference(String key) async {
  final preferences = await SharedPreferences.getInstance();
  return preferences.getString(key)!;
}

OutboundGroup _fixture() => OutboundGroup(
  tag: 'select',
  selected: 'balance',
  items: [
    OutboundInfo(tag: 'balance', tagDisplay: 'Автовыбор', type: 'balancer', isGroup: true),
    OutboundInfo(tag: 'ru-fast', tagDisplay: '🇷🇺 Россия | БЫСТРЫЙ | 1', type: 'proxy'),
    OutboundInfo(tag: 'ru-bypass', tagDisplay: '🇷🇺 Россия | СВЯЗЬ | 2', type: 'proxy'),
    OutboundInfo(tag: 'de-fast', tagDisplay: '🇩🇪 Германия | БЫСТРЫЙ | 3', type: 'proxy'),
    OutboundInfo(tag: 'secret §hide§', tagDisplay: 'Hidden', type: 'proxy'),
  ],
);

class _PreviewProxies extends ProxiesOverviewNotifier {
  @override
  Stream<OutboundGroup?> build() => Stream.value(_fixture());
}

class _LongPreviewProxies extends ProxiesOverviewNotifier {
  @override
  Stream<OutboundGroup?> build() => Stream.value(
    OutboundGroup(
      tag: 'select',
      selected: 'balance',
      items: [
        OutboundInfo(tag: 'balance', tagDisplay: 'Автовыбор', type: 'balancer', isGroup: true),
        for (final (code, name) in [
          ('AT', '🇦🇹 Австрия'),
          ('AR', '🇦🇷 Аргентина'),
          ('AM', '🇦🇲 Армения'),
          ('BY', '🇧🇾 Беларусь'),
          ('BR', '🇧🇷 Бразилия'),
          ('GB', '🇬🇧 Великобритания'),
          ('DE', '🇩🇪 Германия'),
          ('NL', '🇳🇱 Нидерланды'),
          ('FI', '🇫🇮 Финляндия'),
          ('FR', '🇫🇷 Франция'),
          ('US', '🇺🇸 США'),
          ('JP', '🇯🇵 Япония'),
        ]) ...[
          OutboundInfo(tag: '$code-fast', tagDisplay: '$name | БЫСТРЫЙ | 1', type: 'proxy'),
          OutboundInfo(tag: '$code-bypass', tagDisplay: '$name | СВЯЗЬ | 2', type: 'proxy'),
        ],
      ],
    ),
  );
}

class _TestPerAppProxyPage extends PerAppProxyPage {
  const _TestPerAppProxyPage();

  @override
  Future<Set<AppPackageInfo>> getApps(bool hideSystem) async => {
    for (var i = 1; i <= 12; i++)
      AppPackageInfo(
        packageName: 'C:\\Apps\\App_${i.toString().padLeft(2, '0')}\\app_$i.exe',
        name: 'App ${i.toString().padLeft(2, '0')}',
        icon: null,
      ),
  };
}

class _FakeSelectedApps extends PerAppProxy {
  @override
  Stream<Map<String, int>> build(AppProxyMode? mode) => Stream.value({
    'C:\\Apps\\App_01\\app_1.exe': PkgFlag.userSelection.value,
    'C:\\Apps\\App_02\\app_2.exe': PkgFlag.autoSelection.value,
  });

  @override
  Future<void> updatePkg(String pkg) async {
    state = AsyncData({...state.requireValue, pkg: PkgFlag.userSelection.value});
  }
}

class _MobileNavbarPreviewShell extends StatelessWidget {
  const _MobileNavbarPreviewShell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      extendBody: true,
      body: SafeArea(
        top: false,
        bottom: false,
        child: child,
      ),
      bottomNavigationBar: Material(
        key: const ValueKey('preview_mobile_navbar'),
        color: theme.navigationBarTheme.backgroundColor ?? theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(34)),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SafeArea(
              top: false,
              bottom: false,
              child: Padding(
                padding: EdgeInsets.only(top: 18),
                child: HomePremiumAccessButton(padding: EdgeInsets.fromLTRB(16, 0, 16, 4)),
              ),
            ),
            NavigationBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              selectedIndex: 2,
              destinations: const [
                NavigationDestination(icon: Icon(Icons.person_rounded), label: 'Профиль'),
                NavigationDestination(icon: Icon(Icons.power_settings_new_rounded), label: 'Главная'),
                NavigationDestination(icon: Icon(Icons.settings_rounded), label: 'Настройки'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
