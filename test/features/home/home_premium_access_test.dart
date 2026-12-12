import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/home/notifier/home_personal_selection_provider.dart';
import 'package:zeon/features/home/notifier/home_selected_proxy_provider.dart';
import 'package:zeon/features/home/widget/home_premium_access_button.dart';
import 'package:zeon/features/home/widget/home_premium_access_view.dart';
import 'package:zeon/features/profile/model/profile_entity.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/features/proxy/data/proxy_selection_persistence.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

import '../ui/approved_interface_test.dart' as ui;

void main() {
  testWidgets('only the active ZEON subscription controls the offer and countdown', (tester) async {
    final container = await ui.pumpPage(
      tester,
      const Center(child: HomePremiumAccessButton(padding: EdgeInsets.fromLTRB(16, 18, 16, 4))),
    );
    final active = container.read(activeProfileProvider.notifier);
    final fixture = container.read(activeProfileProvider).requireValue! as RemoteProfileEntity;
    final zeon = fixture.copyWith(url: 'https://zeon-vps.link/open/fixture');
    final banner = find.byType(HomePremiumAccessView);
    Future<void> select(ProfileEntity? profile) async {
      active.state = AsyncData(profile);
      await tester.pumpAndSettle();
    }

    await select(zeon);
    expect(tester.widget<HomePremiumAccessView>(banner).remainingDays, 7);

    for (final other in [
      ProfileEntity.local(id: 'local', active: true, name: 'ZEON', lastUpdate: DateTime(2026)),
      null,
      fixture.copyWith(name: 'ZEON', url: 'https://example.invalid/open/fixture'),
      fixture.copyWith(url: 'embedded://mobile-bootstrap/open/fixture'),
    ]) {
      await select(other);
      expect(banner, findsNothing);
      expect(tester.getSize(find.byType(HomePremiumAccessButton)), Size.zero);
    }

    await select(zeon);
    expect(tester.widget<HomePremiumAccessView>(banner).remainingDays, 7);
    await select(zeon.copyWith(subInfo: zeon.subInfo!.copyWith(expire: DateTime.now().add(const Duration(hours: 2)))));
    expect(tester.widget<HomePremiumAccessView>(banner).remainingDays, 1);
    await select(
      zeon.copyWith(subInfo: zeon.subInfo!.copyWith(expire: DateTime.now().subtract(const Duration(minutes: 1)))),
    );
    expect(tester.widget<HomePremiumAccessView>(banner).remainingDays, 0);
  });

  group('shared server pool', () {
    final live = StateProvider<OutboundInfo?>((_) => null);
    final tag = personalServerTag('Home');
    const label = '${personalServerPrefix}Home';
    final automatic = OutboundInfo(
      type: 'balancer',
      tag: 'balance',
      tagDisplay: 'balance',
      groupSelectedTag: tag,
      groupSelectedTagDisplay: label,
    );
    late ProviderContainer container;
    late ProxySelectionPersistence selection;
    late List<PersonalServer> saved;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      selection = ProxySelectionPersistence(preferences);
      saved = PersonalServer.parse('vless://00000000-0000-4000-8000-000000000001@example.org:443#Home');
      container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) => preferences),
          activeProfileProvider.overrideWith(ui.FakeProfile.new),
          personalServersProvider.overrideWith((_) => saved),
          homeSelectedProxyProvider.overrideWith((ref) => ref.watch(live)),
        ],
      );
      addTearDown(container.dispose);
      await container.read(sharedPreferencesProvider.future);
      final fixture = (await container.read(activeProfileProvider.future))! as RemoteProfileEntity;
      container.read(activeProfileProvider.notifier).state = AsyncData(
        fixture.copyWith(url: 'https://api.zeon-vps.online/open/fixture'),
      );
      container.listen(homeZeonSubscriptionProvider, (_, _) {});
    });

    test('live direct and Auto personal leaves hide the offer even on a valid ZEON subscription', () async {
      await selection.stage(const PendingProxySelection(groupTag: 'select', outboundTag: 'ZEON'));
      final current = container.read(live.notifier);
      current.state = OutboundInfo(tag: tag, tagDisplay: label);
      expect(container.read(homeZeonSubscriptionProvider), isNull);
      current.state = automatic;
      expect(container.read(homeZeonSubscriptionProvider), isNull);
      current.state = OutboundInfo(tag: 'balance', groupSelectedTagDisplay: 'ZEON');
      expect(container.read(homeZeonSubscriptionProvider), isNotNull);
    });

    test('Auto remembers the last actual leaf after disconnect, without opening the server list', () async {
      final current = container.read(live.notifier);
      current.state = automatic;
      expect(container.read(homeZeonSubscriptionProvider), isNull);
      current.state = null;
      await container.read(personalServersProvider.future);
      expect(container.read(homeZeonSubscriptionProvider), isNull);
      saved = [];
      container.invalidate(personalServersProvider);
      await container.read(personalServersProvider.future);
      expect(container.read(homeZeonSubscriptionProvider), isNotNull);
    });

    test('offline Auto uses its saved leaf and explicit pending choices take precedence', () async {
      await selection.writeGroupSnapshot(OutboundGroup(tag: 'select', selected: 'balance', items: [automatic]));
      await selection.stage(const PendingProxySelection(groupTag: 'select', outboundTag: 'balance'));
      container.invalidate(homePersonalSelectionProvider);
      await container.read(personalServersProvider.future);
      expect(container.read(homeZeonSubscriptionProvider), isNull);
      await selection.stage(const PendingProxySelection(groupTag: 'select', outboundTag: 'ZEON'));
      container.invalidate(homePersonalSelectionProvider);
      expect(container.read(homeZeonSubscriptionProvider), isNotNull);
      await selection.stage(PendingProxySelection(groupTag: 'select', outboundTag: tag));
      container.invalidate(homePersonalSelectionProvider);
      expect(container.read(homeZeonSubscriptionProvider), isNull);
    });

    test('native display labels without a private suffix must match a saved personal server', () async {
      final current = container.read(live.notifier);
      current.state = OutboundInfo(tag: 'balance', groupSelectedTagDisplay: label);
      expect(container.read(homeZeonSubscriptionProvider), isNull);
      await container.read(personalServersProvider.future);
      expect(container.read(homeZeonSubscriptionProvider), isNull);
      current.state = OutboundInfo(tag: label, tagDisplay: '${personalServerPrefix}Removed');
      expect(container.read(homeZeonSubscriptionProvider), isNotNull);
    });
  });
}
