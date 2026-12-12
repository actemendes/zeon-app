import 'dart:async';

import 'package:dartx/dartx.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:rxdart/rxdart.dart';
import 'package:zeon/core/haptic/haptic_service.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/core/utils/preferences_utils.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/home/notifier/home_personal_selection_provider.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/features/proxy/data/proxy_data_providers.dart';
import 'package:zeon/features/proxy/data/proxy_selection_persistence.dart';
import 'package:zeon/features/proxy/model/proxy_display_name.dart';
import 'package:zeon/features/proxy/model/proxy_failure.dart';
import 'package:zeon/features/proxy/widget/proxy_quality_indicator.dart';
import 'package:zeon/features/stats/data/stats_data_providers.dart';
import 'package:zeon/utils/riverpod_utils.dart';
import 'package:zeon/utils/utils.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';
import 'package:zeon/zeoncore/init_signal.dart';

part 'proxies_overview_notifier.g.dart';

enum ProxiesSort {
  unsorted,
  name,
  delay,
  usage;

  String present(TranslationsEn t) => switch (this) {
    ProxiesSort.unsorted => t.pages.proxies.sortOptions.unsorted,
    ProxiesSort.name => t.pages.proxies.sortOptions.name,
    ProxiesSort.delay => t.pages.proxies.sortOptions.delay,
    ProxiesSort.usage => t.pages.proxies.sortOptions.usage,
  };
}

@Riverpod(keepAlive: true)
class ProxiesSortNotifier extends _$ProxiesSortNotifier with AppLogger {
  late final _pref = PreferencesEntry(
    preferences: ref.watch(sharedPreferencesProvider).requireValue,
    key: "proxies_sort_mode",
    defaultValue: ProxiesSort.delay,
    mapFrom: ProxiesSort.values.byName,
    mapTo: (value) => value.name,
  );

  @override
  ProxiesSort build() {
    final sortBy = _pref.read();
    loggy.info("sort proxies by: [${sortBy.name}]");
    return sortBy;
  }

  Future<void> update(ProxiesSort value) {
    state = value;
    return _pref.write(value);
  }
}

@riverpod
class ProxiesOverviewNotifier extends _$ProxiesOverviewNotifier with AppLogger {
  String? _lastAutoDisplaySignature;
  OutboundGroup? _lastGoodGroup;

  ProxySelectionPersistence get _selectionPersistence =>
      ProxySelectionPersistence(ref.read(sharedPreferencesProvider).requireValue);

  @override
  Stream<OutboundGroup?> build() async* {
    ref.disposeDelay(const Duration(seconds: 15));
    ref.watch(coreRestartSignalProvider);
    final serviceRunning = await ref.watch(serviceRunningProvider.future);
    final sortBy = ref.watch(proxiesSortNotifierProvider);
    if (!serviceRunning) {
      final persistence = _selectionPersistence;
      final cached = _lastGoodGroup ?? persistence.readGroupSnapshot();
      // Offline previews must never become a fallback for the live stream.
      _lastGoodGroup = null;
      var disposed = false;
      ref.onDispose(() => disposed = true);
      List<PersonalServer>? servers;
      try {
        servers = await ref.watch(personalServersProvider.future);
      } catch (_) {
        // Keep ZEON available without trusting obsolete personal rows or
        // overwriting a good snapshot during a temporary storage failure.
        loggy.warning('personal server list unavailable for offline preview');
      }
      if (disposed) return;
      final managed = await ref.watch(managedPersonalServersProvider.future);
      if (disposed) return;
      final preview = _offlineGroup(cached, servers ?? const [], managed, persistence.readPending());
      if (preview == null) {
        if (servers != null && cached != null) await persistence.clearGroupSnapshot();
        throw const ServiceNotRunning();
      }
      final sorted = await _sortOutbounds(preview, sortBy, SystemInfo.create());
      if (disposed) return;
      if (servers != null && cached != null && sorted != null && sorted != cached) {
        await persistence.writeGroupSnapshot(sorted);
      }
      yield sorted;
      return;
    }
    final statsStream = ref
        .watch(statsRepositoryProvider)
        .watchStats()
        .map((event) => event.getOrElse((_) => SystemInfo.create()))
        .startWith(SystemInfo.create());
    // yield* ref
    //     .watch(proxyRepositoryProvider)
    //     .watchProxies()
    //     .throttleTime(
    //       const Duration(milliseconds: 100),
    //       leading: false,
    //       trailing: true,
    //     )
    //     .map(
    //       (event) => event.getOrElse(
    //         (err) {
    //           loggy.warning("error receiving proxies", err);
    //           throw err;
    //         },
    //       ),
    //     )
    //     .asyncMap((proxies) async => _sortOutbounds(proxies, sortBy));
    final proxyStream = ref
        .watch(proxyRepositoryProvider)
        .watchProxies()
        .map(
          (event) => event.match((err) {
            loggy.warning("error receiving proxies, keeping last good snapshot", err);
            return _lastGoodGroup;
          }, (group) => group),
        );
    yield* Rx.combineLatest2<OutboundGroup?, SystemInfo, ({OutboundGroup? proxies, SystemInfo stats})>(
      proxyStream,
      statsStream,
      (proxies, stats) => (proxies: proxies, stats: stats),
    ).asyncMap((event) async {
      final group = await _sortOutbounds(event.proxies, sortBy, event.stats);
      if (group != null) {
        _lastGoodGroup = OutboundGroup()..mergeFromMessage(group);
        await _selectionPersistence.writeGroupSnapshot(_lastGoodGroup!);
      }
      return group;
    });
  }

  OutboundGroup? _offlineGroup(
    OutboundGroup? cached,
    List<PersonalServer> servers,
    List<ManagedPersonalServer> managed,
    PendingProxySelection? pending,
  ) {
    // The core's main selector is always 'select'. Before its first snapshot
    // only real saved endpoints can be staged; don't invent an Auto group.
    final group = cached == null || cached.tag.isEmpty
        ? OutboundGroup(tag: 'select', type: 'selector', selectable: true)
        : (OutboundGroup()..mergeFromMessage(cached));
    if (group.tag != 'select') return group;
    group.items.removeWhere((item) => isPersonalServerTag(item.tag));
    for (final server in [
      for (final item in servers) (tag: personalServerTag(item.name), protocol: item.protocol),
      for (final item in managed) (tag: item.tag, protocol: item.protocol),
    ]) {
      // A replacement can keep the original name. Never pass the previous
      // endpoint's latency, address or health on to its replacement.
      group.items.add(
        OutboundInfo(
          tag: server.tag,
          tagDisplay: server.tag.split('§').first.trim(),
          type: server.protocol,
          isVisible: true,
          urlTestStatus: 'not_tested',
        ),
      );
    }
    if (group.items.isEmpty) return null;
    final tags = group.items.map((item) => item.tag).toSet();
    if (pending != null && pending.groupTag == group.tag && tags.contains(pending.outboundTag)) {
      group.selected = pending.outboundTag;
    } else if (isPersonalServerTag(group.selected) && !tags.contains(group.selected)) {
      group.selected = tags.contains('balance') ? 'balance' : '';
    }
    for (final item in group.items) {
      item.isSelected = item.tag == group.selected;
      if (isPersonalServerTag(item.groupSelectedTag) && !tags.contains(item.groupSelectedTag)) {
        item.clearGroupSelectedTag();
        item.clearGroupSelectedTagDisplay();
        item.tagDisplay = item.tagDisplay.split(' • ').first;
      }
    }
    return group;
  }

  // Future<List<OutboundGroup>> _sortOutbounds(
  //   List<OutboundGroup> proxies,
  //   ProxiesSort sortBy,
  // ) async {
  //   final groupWithSelected = {
  //     for (final o in proxies) o.tag: o.selected,
  //   };
  //   final sortedProxies = <OutboundGroup>[];
  //   for (final group in proxies) {
  //     final sortedItems = switch (sortBy) {
  //       ProxiesSort.name => group.items.sortedWith((a, b) {
  //           if (a.isGroup && !b.isGroup) return -1;
  //           if (!a.isGroup && b.isGroup) return 1;
  //           return a.tag.compareTo(b.tag);
  //         }),
  //       ProxiesSort.delay => group.items.sortedWith((a, b) {
  //           if (a.isGroup && !b.isGroup) return -1;
  //           if (!a.isGroup && b.isGroup) return 1;

  //           final ai = a.urlTestDelay;
  //           final bi = b.urlTestDelay;
  //           if (ai == 0 && bi == 0) return -1;
  //           if (ai == 0 && bi > 0) return 1;
  //           if (ai > 0 && bi == 0) return -1;
  //           return ai.compareTo(bi);
  //         }),
  //       ProxiesSort.unsorted => group.items,
  //     };
  //     final items = <OutboundInfo>[];
  //     for (final item in sortedItems) {
  //       // if (groupWithSelected.keys.contains(item.tag)) {
  //       //   items.add(item.copyWith(selectedTag: groupWithSelected[item.tag]));
  //       // } else {
  //       items.add(item);
  //       // }
  //     }
  //     group.items.clear();
  //     group.items.addAll(items);
  //     sortedProxies.add(group);
  //   }
  //   return sortedProxies;
  // }

  Future<OutboundGroup?> _sortOutbounds(OutboundGroup? proxies, ProxiesSort sortBy, SystemInfo stats) async {
    if (proxies == null) return null;

    final sortedItems = switch (sortBy) {
      ProxiesSort.name => proxies.items.sortedWith((a, b) {
        if (a.isGroup && !b.isGroup) return -1;
        if (!a.isGroup && b.isGroup) return 1;
        return a.tag.compareTo(b.tag);
      }),
      ProxiesSort.delay => proxies.items.sortedWith((a, b) {
        return compareOutboundsByPingQuality(a, b);
      }),
      ProxiesSort.unsorted => proxies.items,
      ProxiesSort.usage => proxies.items.sortedWith((a, b) {
        if (a.isGroup && !b.isGroup) return -1;
        if (!a.isGroup && b.isGroup) return 1;
        return (b.upload + b.download).compareTo(a.upload + a.download);
      }),
    };
    final items = <OutboundInfo>[];
    for (final item in sortedItems) {
      if (shouldHideProxyOption(tag: item.tag, tagDisplay: item.tagDisplay)) {
        continue;
      }
      _resolveAutoDisplayName(item, sortedItems, stats);
      // if (groupWithSelected.keys.contains(item.tag)) {
      //   items.add(item.copyWith(selectedTag: groupWithSelected[item.tag]));
      // } else {
      items.add(item);
      // }
    }
    proxies.items.clear();
    proxies.items.addAll(items);
    return proxies;
  }

  void _resolveAutoDisplayName(OutboundInfo item, List<OutboundInfo> allItems, SystemInfo stats) {
    if (!isAutoSelectedOutbound(item)) return;
    final realTag = item.hasGroupSelectedTag() ? item.groupSelectedTag.trim() : '';
    final realItem =
        findOutboundByTagOrDisplay(allItems, realTag) ??
        findOutboundByTagOrDisplay(allItems, item.hasGroupSelectedTagDisplay() ? item.groupSelectedTagDisplay : null);
    if (realItem != null) {
      item.groupSelectedTag = realItem.tag;
      item.groupSelectedTagDisplay = realItem.tagDisplay;
      _logAutoDisplay(item, realItem);
      return;
    }

    final fromStats = extractRealOutboundTag(stats.currentOutbound);
    final statsItem = findOutboundByTagOrDisplay(allItems, fromStats);
    if (statsItem != null) {
      item.groupSelectedTag = statsItem.tag;
      item.groupSelectedTagDisplay = statsItem.tagDisplay;
      _logAutoDisplay(item, statsItem);
    }
  }

  void _logAutoDisplay(OutboundInfo autoItem, OutboundInfo realItem) {
    final flag = resolveProxyCountryCode(
      tagDisplay: realItem.tagDisplay,
      fallbackCountryCode: realItem.ipinfo.countryCode,
    );
    final signature = '${autoItem.tag}|${realItem.tag}|${realItem.tagDisplay}|$flag';
    if (signature == _lastAutoDisplaySignature) return;
    _lastAutoDisplaySignature = signature;
    loggy.info(
      '[AutoDisplay] selectedTag=${autoItem.tag} realOutboundTag=${realItem.tag} '
      'realDisplayName=${realItem.tagDisplay} realFlag=$flag',
    );
  }

  // Future<void> changeProxy(String groupTag, String outboundTag) async {
  //   loggy.debug(
  //     "changing proxy, group: [$groupTag] - outbound: [$outboundTag]",
  //   );
  //   if (state case AsyncData(value: final outbounds)) {
  //     await ref.read(hapticServiceProvider.notifier).lightImpact();
  //     await ref.read(proxyRepositoryProvider).selectProxy(groupTag, outboundTag).getOrElse((err) {
  //       loggy.warning("error selecting outbound", err);
  //       throw err;
  //     }).run();
  //     final outboundg = outbounds.where((e) => e.tag == groupTag).firstOrNull;
  //     if (outboundg != null) {
  //       final newselected = outboundg.items.where((e) => e.tag == outboundTag).firstOrNull;
  //       if (newselected != null) {
  //         newselected.isSelected = true;
  //         outboundg.selected = newselected;
  //       }
  //     }
  //     state = AsyncData(
  //       [...outbounds],
  //     ).copyWithPrevious(state);
  //   }
  // }

  Future<void> changeProxy(String groupTag, String outboundTag) async {
    loggy.debug("changing proxy, group: [$groupTag] - outbound: [$outboundTag]");
    if (!state.hasValue) return;
    final current = state.value;
    if (current == null || current.tag != groupTag || !current.items.any((item) => item.tag == outboundTag)) return;
    // combineLatest retains this snapshot for subsequent statistics ticks.
    // Update it only after native acknowledgement and successful persistence,
    // so those ticks cannot restore the pre-selection value.
    final outbounds = current;
    await ref.read(hapticServiceProvider.notifier).lightImpact();
    final pending = PendingProxySelection(groupTag: groupTag, outboundTag: outboundTag);
    final serviceRunning = await ref.read(serviceRunningProvider.future);
    if (serviceRunning) {
      final result = await ref.read(proxyRepositoryProvider).selectProxy(groupTag, outboundTag).run();
      result.match((failure) => throw failure, (_) {});
    } else {
      loggy.info('outbound selection staged for the next VPN startup');
    }
    // An explicit offline choice is intent for the next start. A live choice
    // becomes persistent only after the core accepts it; rejection changes
    // neither the visible selection nor the next-start preference.
    if (!await _selectionPersistence.stage(pending)) {
      throw StateError('failed to persist outbound selection');
    }
    final newselected = outbounds.items.where((e) => e.tag == outboundTag).firstOrNull;
    if (newselected != null) {
      for (final item in outbounds.items) {
        item.isSelected = item.tag == outboundTag;
      }
      newselected.isSelected = true;
      outbounds.selected = newselected.tag;
      state = AsyncValue.data(outbounds);
      if (!serviceRunning) ref.invalidate(homePersonalSelectionProvider);
      if (serviceRunning) _lastGoodGroup = OutboundGroup()..mergeFromMessage(outbounds);
      await _selectionPersistence.writeGroupSnapshot(outbounds);
    }
  }

  Future<void> urlTest(String groupTag) async {
    loggy.debug("testing group: [$groupTag]");
    if (state.hasValue && await ref.read(serviceRunningProvider.future)) {
      await ref.read(hapticServiceProvider.notifier).lightImpact();
      await ref.read(proxyRepositoryProvider).urlTest(groupTag).getOrElse((err) {
        loggy.error("error testing group", err);
        throw err;
      }).run();
    }
  }
}
