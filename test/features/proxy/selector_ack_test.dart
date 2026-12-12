import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/features/proxy/data/proxy_data_providers.dart';
import 'package:zeon/features/proxy/data/proxy_repository.dart';
import 'package:zeon/features/proxy/data/proxy_selection_persistence.dart';
import 'package:zeon/features/proxy/model/proxy_failure.dart';
import 'package:zeon/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:zeon/features/stats/data/stats_data_providers.dart';
import 'package:zeon/features/stats/data/stats_repository.dart';
import 'package:zeon/features/stats/model/stats_failure.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final personal = PersonalServer.parse('vless://00000000-0000-4000-8000-000000000001@edge.example:443#Home');
  final home = personalServerTag('Home');
  test('statistics do not revert an acknowledged live selection', () async {
    SharedPreferences.setMockInitialValues({'haptic_feedback': false});
    final preferences = await SharedPreferences.getInstance();
    final stats = _ChangingStats();
    var personalReads = 0;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => preferences),
        proxyRepositoryProvider.overrideWithValue(_AcceptingRepository()),
        statsRepositoryProvider.overrideWithValue(stats),
        serviceRunningProvider.overrideWith((_) => true),
        personalServersProvider.overrideWith((_) {
          personalReads++;
          return personal;
        }),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(stats.controller.close);
    await container.read(sharedPreferencesProvider.future);
    final subscription = container.listen(proxiesOverviewNotifierProvider, (_, _) {});
    addTearDown(subscription.close);
    final live = await container.read(proxiesOverviewNotifierProvider.future);
    expect(live!.items.map((item) => item.tag), isNot(contains(home)));
    expect(personalReads, 0, reason: 'only the core knows which servers are active');
    await container.read(proxiesOverviewNotifierProvider.notifier).changeProxy('select', 'server-b');
    expect(container.read(proxiesOverviewNotifierProvider).requireValue?.selected, 'server-b');
    stats.controller.add(right(SystemInfo()));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      container.read(proxiesOverviewNotifierProvider).requireValue?.selected,
      'server-b',
      reason: 'a stats tick is not a new native selector snapshot',
    );
  });
  test('offline choice survives provider restart without calling the stopped core', () async {
    SharedPreferences.setMockInitialValues({'haptic_feedback': false});
    final preferences = await SharedPreferences.getInstance();
    final repository = _RejectingRepository();
    final group = (await repository.watchProxies().first).getOrElse((_) => null)!;
    await ProxySelectionPersistence(preferences).writeGroupSnapshot(group);
    ProviderContainer createContainer() => ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => preferences),
        proxyRepositoryProvider.overrideWithValue(repository),
        serviceRunningProvider.overrideWith((_) => false),
        personalServersProvider.overrideWith((_) => const []),
      ],
    );
    final first = createContainer();
    await first.read(sharedPreferencesProvider.future);
    final subscription = first.listen(proxiesOverviewNotifierProvider, (_, _) {});
    await first.read(proxiesOverviewNotifierProvider.future);
    await first.read(proxiesOverviewNotifierProvider.notifier).changeProxy('select', 'server-b');
    expect(repository.calls, 0);
    expect(ProxySelectionPersistence(preferences).readPending()?.outboundTag, 'server-b');
    subscription.close();
    first.dispose();
    final restarted = createContainer();
    addTearDown(restarted.dispose);
    await restarted.read(sharedPreferencesProvider.future);
    final restored = await restarted.read(proxiesOverviewNotifierProvider.future);
    expect(restored?.selected, 'server-b');
    expect(repository.calls, 0);
  });

  test('without a snapshot only saved servers are selectable; a rename keeps the pending choice', () async {
    SharedPreferences.setMockInitialValues({'haptic_feedback': false});
    final preferences = await SharedPreferences.getInstance();
    final store = ProxySelectionPersistence(preferences);
    var saved = personal;
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => preferences),
        serviceRunningProvider.overrideWith((_) => false),
        personalServersProvider.overrideWith((_) => saved),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);
    final listener = container.listen(proxiesOverviewNotifierProvider, (_, _) {});
    addTearDown(listener.close);
    final initial = await container.read(proxiesOverviewNotifierProvider.future);
    expect(initial!.tag, 'select');
    expect(initial.items.single.tag, home);
    expect(initial.items.single.tagDisplay, '${personalServerPrefix}Home');
    expect(initial.items.single.urlTestStatus, 'not_tested');
    expect(initial.items.single.host, isEmpty);
    await container.read(proxiesOverviewNotifierProvider.notifier).changeProxy('select', home);
    expect(store.readPending()?.outboundTag, home);

    saved = [personal.single.renamed('Work')];
    final work = personalServerTag('Work');
    await store.clearRemovedPersonalSelection([work], renamedFrom: home, renamedTo: work);
    container.invalidate(personalServersProvider);
    await container.pump();
    final updated = await container.read(proxiesOverviewNotifierProvider.future);
    expect(updated!.items.single.tag, work);
    expect(updated.selected, work);
    expect(store.readPending()?.outboundTag, work);
    expect(store.readGroupSnapshot()?.items.single.tag, work);
  });

  test('offline refresh removes old personal rows and stale Auto labels without deleting ZEON', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final store = ProxySelectionPersistence(preferences);
    const operator = '${personalServerPrefix}Home § 0';
    await store.writeGroupSnapshot(
      OutboundGroup(
        tag: 'select',
        selected: home,
        items: [
          OutboundInfo(
            tag: 'balance',
            type: 'balancer',
            isGroup: true,
            tagDisplay: 'Auto • Home',
            groupSelectedTag: home,
            groupSelectedTagDisplay: 'Home',
          ),
          OutboundInfo(tag: operator, tagDisplay: 'Home', urlTestDelay: 45),
          OutboundInfo(tag: home, isSelected: true),
        ],
      ),
    );
    await store.stage(PendingProxySelection(groupTag: 'select', outboundTag: home));
    await store.clearRemovedPersonalSelection([]);
    expect(store.readPending(), isNull);
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => preferences),
        serviceRunningProvider.overrideWith((_) => false),
        personalServersProvider.overrideWith((_) => const []),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);
    final result = await container.read(proxiesOverviewNotifierProvider.future);
    expect(result!.selected, 'balance');
    expect(result.items.map((item) => item.tag), ['balance', operator]);
    expect(result.items.first.hasGroupSelectedTag(), isFalse);
    expect(result.items.first.tagDisplay, 'Auto');
    expect(result.items.last.urlTestDelay, 45);
    expect(store.readGroupSnapshot()?.items.map((item) => item.tag), ['balance', operator]);
    await store.stage(const PendingProxySelection(groupTag: 'select', outboundTag: operator));
    await store.clearRemovedPersonalSelection([]);
    expect(store.readPending()?.outboundTag, operator);
  });
  test('a rejected live selection must not replace the runtime-confirmed server', () async {
    SharedPreferences.setMockInitialValues({'haptic_feedback': false});
    final preferences = await SharedPreferences.getInstance();
    final repository = _RejectingRepository();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => preferences),
        proxyRepositoryProvider.overrideWithValue(repository),
        statsRepositoryProvider.overrideWithValue(_Stats()),
        serviceRunningProvider.overrideWith((_) => true),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);
    final sub = container.listen(proxiesOverviewNotifierProvider, (_, _) {});
    addTearDown(sub.close);
    final initial = await container.read(proxiesOverviewNotifierProvider.future);
    expect(initial!.selected, 'server-a');
    Object? rejection;
    try {
      await container.read(proxiesOverviewNotifierProvider.notifier).changeProxy('select', 'server-b');
    } catch (error) {
      rejection = error;
    }
    expect(repository.calls, 1);
    expect(
      container.read(proxiesOverviewNotifierProvider).requireValue!.selected,
      'server-a',
      reason: 'runtime rejected server-b and remains on server-a',
    );
    expect(rejection, isNotNull, reason: 'the caller must observe the failed live selection');
    expect(
      ProxySelectionPersistence(preferences).readPending(),
      isNull,
      reason: 'a rejected live choice must not be silently applied on the next startup',
    );
  });
}

class _RejectingRepository implements ProxyRepository {
  int calls = 0;
  @override
  Stream<Either<ProxyFailure, OutboundGroup?>> watchProxies() => Stream.value(
    right(
      OutboundGroup(
        tag: 'select',
        type: 'selector',
        selected: 'server-a',
        items: [
          OutboundInfo(tag: 'server-a', tagDisplay: 'Server A', type: 'proxy', isSelected: true, isVisible: true),
          OutboundInfo(tag: 'server-b', tagDisplay: 'Server B', type: 'proxy', isVisible: true),
        ],
      ),
    ),
  );
  @override
  TaskEither<ProxyFailure, Unit> selectProxy(String groupTag, String outboundTag) {
    calls++;
    return TaskEither.left(const ProxyUnexpectedFailure('core rejected selection'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Stats implements StatsRepository {
  @override
  Stream<Either<StatsFailure, SystemInfo>> watchStats() => const Stream.empty();
}

class _AcceptingRepository extends _RejectingRepository {
  @override
  TaskEither<ProxyFailure, Unit> selectProxy(String groupTag, String outboundTag) => TaskEither.right(unit);
}

class _ChangingStats implements StatsRepository {
  final controller = StreamController<Either<StatsFailure, SystemInfo>>();
  @override
  Stream<Either<StatsFailure, SystemInfo>> watchStats() => controller.stream;
}
