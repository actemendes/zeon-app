import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/features/proxy/overview/auto_selection_settings.dart';
import 'package:zeon/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:zeon/features/proxy/overview/proxies_overview_page.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';
import 'package:zeon/gen/translations_ru.g.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

import '../ui/approved_interface_test.dart' as ui;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('groups leaves by backend kind and country without technical entries', () {
    final groups = buildAutoSelectionGroups(_fixture().items, TranslationsRu());
    expect(groups.map((group) => group.id), ['kind:fast', 'kind:bypass', 'country:DE', 'country:RU']);
    expect(groups.singleWhere((group) => group.id == 'country:RU').tags, {'ru-fast', 'ru-bypass'});
    expect(groups.singleWhere((group) => group.id == 'kind:fast').tags, {'ru-fast', 'de-fast'});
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
