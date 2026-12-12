// Dedicated finite validation executable, never a production entrypoint.
// Build only through `scripts/build.ps1 -Action android-runtime`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:grpc/grpc.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:zeon/bootstrap.dart';
import 'package:zeon/core/app_info/app_info_provider.dart';
import 'package:zeon/core/model/environment.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/connection/model/connection_status.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/profile/data/profile_data_providers.dart';
import 'package:zeon/features/profile/data/subscription_url_policy.dart';
import 'package:zeon/features/profile/model/profile_entity.dart' show ProfileType;
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/proxy/data/proxy_selection_persistence.dart';
import 'package:zeon/features/proxy/model/proxy_failure.dart';
import 'package:zeon/features/proxy/overview/proxies_overview_notifier.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';
import 'package:zeon/features/settings/notifier/config_option/config_option_notifier.dart';
import 'package:zeon/singbox/model/core_status.dart';
import 'package:zeon/singbox/model/singbox_config_enum.dart';
import 'package:zeon/zeoncore/generated/v2/hcommon/common.pb.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';
import 'package:zeon/zeoncore/vpn_session_snapshot.dart';
import 'package:zeon/zeoncore/zeon_core_service.dart';
import 'package:zeon/zeoncore/zeon_core_service_provider.dart';

import 'android_catalog_probe.dart';
import 'android_personal_tiers.dart';
import 'runtime_core_snapshot.dart' show resolveRuntimeLeaf, retryWhileTransient, safeId, trimNativeTag;
import 'runtime_p03_r17_validation.dart';

const _sourceSha = String.fromEnvironment('zeon_source_sha');
const _buildType = String.fromEnvironment('zeon_build_type');
const _buildUtc = String.fromEnvironment('zeon_build_utc');
const _runtimeGuard = bool.fromEnvironment('zeon_android_runtime_validation');
const _cancelObservation = Duration(seconds: 150);
const _connectTimeout = Duration(seconds: 45);
const _cleanupTimeout = Duration(seconds: 90);
const _trafficTargets = <String>[
  'https://speed.cloudflare.com/__down?bytes=4096',
  'https://captive.apple.com/hotspot-detect.html',
];

class _HarnessView extends StatelessWidget {
  const _HarnessView();

  @override
  Widget build(BuildContext context) => const MaterialApp(
    debugShowCheckedModeBanner: false,
    home: ColoredBox(
      color: Colors.black,
      child: Center(
        child: Text('ZEON Android runtime validation', style: TextStyle(color: Colors.white)),
      ),
    ),
  );
}

class _AndroidRuntimeHarness {
  _AndroidRuntimeHarness(this.container);

  final ProviderContainer container;
  final List<Map<String, Object?>> events = [];
  final List<Map<String, Object?>> traffic = [];
  late final ZeonCoreService core = container.read(zeonCoreServiceProvider);
  late final List<String> originalAutoExcludedGroups = List<String>.of(
    container.read(ConfigOptions.autoSelectExcludedGroups),
  );
  late final List<String> originalAutoExcludedOutbounds = List<String>.of(
    container.read(ConfigOptions.autoSelectExcludedOutbounds),
  );
  String? originalProxySelection;

  ConnectionNotifier get notifier => container.read(connectionNotifierProvider.notifier);

  Future<void> initialize({required bool importing}) async {
    await container.read(connectionNotifierProvider.future).timeout(const Duration(minutes: 4));
    await container.read(Preferences.introCompleted.notifier).update(true);
    if (!importing && container.read(activeProfileProvider).valueOrNull == null) {
      throw StateError('Authorized Android profile fixture is missing');
    }
    await container.read(ConfigOptions.serviceMode.notifier).update(ServiceMode.tun);
    await _ensureStopped('initial');
    _event('harness_ready');
  }

  Future<void> run([String scenario = 'legacy']) async {
    if (scenario != 'auto-exclusions') {
      await _runS06('app-connecting');
      await _runS06('core-starting');
      await _runS02();
      await _runP03R17();
      return;
    }
    // The app reconnects from ConnectionWrapper (a widget listener) when
    // ConfigOptionNotifier requests a restart. This harness has no widget tree,
    // so it mirrors that production listener to exercise the same reconnect.
    final configReconnect = container.listen<AsyncValue<bool>>(configOptionNotifierProvider, (previous, next) {
      if (next case AsyncData(value: true)) {
        _event('auto_exclusions_config_reconnect_requested');
        unawaited(
          Future<void>(() async {
            await notifier.reconnect(await container.read(activeProfileProvider.future));
          }).catchError(
            (Object error) => _event('auto_exclusions_config_reconnect_failed', {'error_type': '${error.runtimeType}'}),
          ),
        );
      }
    });
    try {
      await _runAutoExclusions();
    } finally {
      await _ensureStopped('auto-exclusions-restore');
      configReconnect.close();
      if (originalProxySelection != null) {
        final group = await _selectorGroup();
        if (group.items.any((item) => item.tag == originalProxySelection)) {
          await container
              .read(proxiesOverviewNotifierProvider.notifier)
              .changeProxy(group.tag, originalProxySelection!);
        }
      }
      await Future.wait([
        container.read(ConfigOptions.autoSelectExcludedGroups.notifier).update(originalAutoExcludedGroups),
        container.read(ConfigOptions.autoSelectExcludedOutbounds.notifier).update(originalAutoExcludedOutbounds),
      ]);
      _event('auto_exclusions_preferences_restored');
    }
  }

  Future<void> runSubscription(String fixture, Directory directory, {required bool snapshot}) async {
    final repository = await container.read(profileRepositoryProvider.future);
    final source = container.read(profileDataSourceProvider);
    final previous = await source.getActiveProfile();
    if (!snapshot && await source.getByUrl(fixture) != null) {
      throw StateError('Subscription scenario requires a fresh fixture');
    }
    final blockAds = container.read(ConfigOptions.blockAds);
    final preferences = await container.read(sharedPreferencesProvider.future);
    final saved = {
      for (final key in [pendingProxySelectionPreferenceKey, proxyGroupSnapshotPreferenceKey])
        key: preferences.getString(key),
    };
    final ready = File('${directory.path}/android-runtime-ready.txt');
    var observationSeconds = 30;
    final observation = File('${directory.path}/android-runtime-hold-seconds.txt');
    if (snapshot && await observation.exists()) {
      final seconds = int.tryParse((await observation.readAsString()).trim());
      await observation.delete();
      if (seconds == null || seconds < 30 || seconds > 1200) {
        throw StateError('Invalid observation duration');
      }
      observationSeconds = seconds;
    }
    String? importedId;
    try {
      _event('subscription_import_started');
      await container.read(ConfigOptions.blockAds.notifier).update(true);
      final task = snapshot ? repository.addLocal(fixture) : repository.upsertRemote(fixture);
      (await task.run()).getOrElse((failure) => throw failure);
      final imported = snapshot ? await source.getActiveProfile() : await source.getByUrl(fixture);
      if (imported == null ||
          imported.id == previous?.id ||
          (snapshot ? imported.type != ProfileType.local : imported.url != fixture)) {
        throw StateError('Missing imported profile');
      }
      importedId = imported.id;
      (await repository.setAsActive(imported.id).run()).getOrElse((failure) => throw failure);
      await _until(
        () => container.read(activeProfileProvider).valueOrNull?.id == imported.id,
        'active subscription',
        const Duration(seconds: 10),
      );
      _event('subscription_import_verified');
      await _connectAndVerify('subscription');
      final group = await _selectorGroup();
      final stable = await _probeSubscription(group.tag);
      if (stable.length < 2) throw StateError('Two stable leaves required');
      var passed = 0;
      for (final tag in stable.take(5)) {
        final id = await safeId(tag);
        var stage = 'selection';
        try {
          await _selectorGroup();
          await container.read(proxiesOverviewNotifierProvider.notifier).changeProxy(group.tag, tag);
          stage = 'native';
          await _verifyNativeManual(group.tag, tag);
          await _until(
            () => core.authoritativeSessionSnapshot?.provesConnected == true,
            'manual selector ready',
            const Duration(seconds: 10),
          );
          stage = 'traffic';
          await _verifyTraffic('subscription-$id', expectedVpn: true, fresh: true);
          stage = 'confirmation';
          await _verifyNativeManual(group.tag, tag);
          if (container.read(activeProfileProvider).valueOrNull?.id != imported.id ||
              core.authoritativeSessionSnapshot?.provesConnected != true) {
            throw StateError('Subscription runtime changed during traffic');
          }
        } catch (error) {
          _event('manual_leaf_failed', {'id': id, 'stage': stage, 'error_type': error.runtimeType.toString()});
          continue;
        }
        _event('manual_leaf_verified', {'id': id});
        if (++passed == 1) {
          // Allow a second Android UID to independently check the live VPN.
          await ready.writeAsString('ready', flush: true);
          await Future<void>.delayed(Duration(seconds: observationSeconds));
          await ready.delete();
        }
        if (passed == 2) break;
      }
      if (passed < 2) throw StateError('Insufficient verified manual leaves');
      // The service UID is excluded from TUN by VPNService.Builder. A raw
      // socket from here would time out even for an allowed domain. The
      // independent Android UID checks DNS and HTTP during the ready window.
      _event('subscription_requires_external_dns_proof');
    } finally {
      try {
        await _ensureStopped('subscription');
      } finally {
        if (await ready.exists()) await ready.delete();
        if (importedId != null) {
          (await repository.deleteById(importedId, true).run()).getOrElse((failure) => throw failure);
          if (previous != null) {
            (await repository.setAsActive(previous.id).run()).getOrElse((failure) => throw failure);
          }
        }
        await container.read(ConfigOptions.blockAds.notifier).update(blockAds);
        for (final entry in saved.entries) {
          final value = entry.value;
          if (value == null) {
            await preferences.remove(entry.key);
          } else {
            await preferences.setString(entry.key, value);
          }
        }
        _event('subscription_cleanup_complete');
      }
    }
  }

  Future<List<String>> _probeSubscription(String groupTag) async {
    // Keep the native order. The UI sorts by delay and may move a server between rounds.
    final client = core.core.backgroundCommandClient;
    final groups = await client.outboundsInfo(Empty()).first.timeout(const Duration(seconds: 8));
    final tags = groups.items
        .firstWhere((group) => group.tag == groupTag)
        .items
        .where(
          (item) =>
              item.isVisible &&
              !item.isGroup &&
              !const {'selector', 'urltest', 'direct', 'block', 'dns', 'balancer', 'custom'}.contains(item.type),
        )
        .map((item) => item.tag)
        .toSet()
        .toList();
    _event('subscription_pool', {'available': tags.length});
    final successes = List.filled(tags.length, 0);
    for (var round = 1; round <= 3; round++) {
      var next = 0;
      Future<void> worker() async {
        while (next < tags.length) {
          final index = next++;
          final tag = tags[index];
          final reply = await client.urlTest(
            UrlTestRequest(tag: 'zeon-android-validation-204:$tag'),
            options: CallOptions(timeout: const Duration(seconds: 12)),
          );
          if (reply.code != ResponseCode.OK) throw StateError('Validation probe unavailable');
          final measurement = jsonDecode(reply.message) as Map<String, dynamic>;
          final status = measurement['status'] as int;
          final elapsed = measurement['elapsed_ms'] as int;
          if (status == 204 && elapsed <= 8000) successes[index]++;
          traffic.add({
            'label': 'subscription-204',
            'round': round,
            'index': index + 1,
            'id': await safeId(tag),
            'http_status': status,
            'elapsed_ms': elapsed,
            'stage': measurement['stage'],
            'phase': measurement['phase'],
            'type': groups.items
                .firstWhere((group) => group.tag == groupTag)
                .items
                .firstWhere((item) => item.tag == tag)
                .type,
          });
        }
      }

      await Future.wait(List.generate(8, (_) => worker()));
      _event('subscription_round', {'round': round, 'stable': successes.where((n) => n == round).length});
    }
    return [
      for (var i = 0; i < tags.length; i++)
        if (successes[i] == 3) tags[i],
    ];
  }

  Future<void> _runAutoExclusions() async {
    await _connectAndVerify('auto-exclusions-baseline');
    final group = await _selectorGroup();
    originalProxySelection ??= group.selected;
    final auto = group.items.firstWhere(
      (item) => item.tag == 'balance' || item.type == 'balancer',
      orElse: () => throw StateError('Automatic proxy selector is unavailable'),
    );
    if (group.selected != auto.tag) {
      await container.read(proxiesOverviewNotifierProvider.notifier).changeProxy(group.tag, auto.tag);
    }
    await _verifyNativeSelector(group.tag, auto.tag);
    await _verifyTraffic('auto-exclusions-baseline', expectedVpn: true);
    final baselineLeaf = await _waitForConcreteLeaf(group.tag, auto.tag);
    final country = _autoExclusionCountry(baselineLeaf);
    if (country == null) throw StateError('Auto exclusion acceptance requires a country-tagged baseline server');
    final leaves = group.items
        .where(
          (item) =>
              item.isVisible &&
              !item.isGroup &&
              !const {'selector', 'urltest', 'direct', 'block', 'dns', 'balancer', 'custom'}.contains(item.type),
        )
        .toList(growable: false);
    final excluded = leaves.where((item) => _autoExclusionCountry(item) == country).toList(growable: false);
    if (excluded.isEmpty || excluded.length == leaves.length) {
      throw StateError('Auto exclusion fixture must leave at least one server available');
    }
    final excludedTags = excluded.map((item) => item.tag).toSet();
    final excludedGroup = 'country:$country';
    _event('auto_exclusions_baseline_verified', {
      'runtime_outbound_id': await safeId(baselineLeaf.tag),
      'excluded_group': excludedGroup,
      'excluded_outbound_ids': await Future.wait(excluded.map((item) => safeId(item.tag))),
      'available_outbound_count': leaves.length - excluded.length,
    });

    final generationBefore = core.authoritativeSessionSnapshot?.generation;
    if (generationBefore == null || generationBefore <= 0) {
      throw StateError('Auto exclusion baseline generation is unavailable');
    }
    await Future.wait([
      container.read(ConfigOptions.autoSelectExcludedGroups.notifier).update([excludedGroup]),
      container.read(ConfigOptions.autoSelectExcludedOutbounds.notifier).update(excludedTags.toList()..sort()),
    ]);
    await _until(
      () {
        final generation = core.authoritativeSessionSnapshot?.generation;
        return container.read(connectionNotifierProvider).valueOrNull is Connected &&
            core.currentState is CoreStarted &&
            generation != null &&
            generation > generationBefore &&
            core.authoritativeSessionSnapshot?.provesConnected == true;
      },
      'auto exclusion reconnect readiness',
      _connectTimeout,
    );
    await _verifyNativeSelector(group.tag, auto.tag);
    _event('auto_exclusions_reconnect_verified', {'generation_advanced': true});

    final allowedIds = <String>{};
    for (var attempt = 1; attempt <= 3; attempt++) {
      await _verifyTraffic('auto-exclusions-filtered-$attempt', expectedVpn: true);
      final leaf = await _waitForConcreteLeaf(group.tag, auto.tag);
      if (excludedTags.contains(leaf.tag)) throw StateError('Automatic selection used an excluded server');
      allowedIds.add(await safeId(leaf.tag));
      _event('auto_exclusions_allowed_leaf_verified', {
        'attempt': attempt,
        'runtime_outbound_id': await safeId(leaf.tag),
      });
    }

    final manual = excluded.first;
    // The overview stream is rebuilt by the reconnect, and changeProxy() is a
    // no-op until it has a value, so wait for the post-reconnect group first.
    final manualGroup = await _selectorGroup();
    if (!manualGroup.items.any((item) => item.tag == manual.tag)) {
      throw StateError('Full manual selector dropped an excluded server');
    }
    await container.read(proxiesOverviewNotifierProvider.notifier).changeProxy(manualGroup.tag, manual.tag);
    await _verifyNativeManual(manualGroup.tag, manual.tag);
    await _verifyTraffic('auto-exclusions-manual', expectedVpn: true);
    _event('auto_exclusions_manual_leaf_verified', {
      'runtime_outbound_id': await safeId(manual.tag),
      'allowed_leaf_ids': allowedIds.toList()..sort(),
    });
    await _disconnectAndVerify('auto-exclusions');
  }

  Future<void> _runP03R17() async {
    final validation = RuntimeP03R17Validation(container);
    _event('p03_data_checks_started');
    _event('p03_data_checks_passed', await validation.runDataAndErrorChecks());

    _event('r17_disconnected_refresh_started');
    final disconnectedRefresh = await validation.refreshActiveRemoteProfile();
    final stopped =
        container.read(connectionNotifierProvider).valueOrNull is Disconnected &&
        core.currentState is CoreStopped &&
        core.authoritativeSessionSnapshot?.provesConnected != true;
    if (!stopped) throw StateError('R17 disconnected refresh changed VPN runtime ownership');
    await _verifyTraffic('r17-disconnected-refresh', expectedVpn: false);
    _event('r17_disconnected_refresh_passed', disconnectedRefresh);

    await _connectAndVerify('r17-connect');
    var group = await _selectorGroup();
    final auto = group.items.firstWhere(
      (item) => item.tag == 'balance' || item.type == 'balancer',
      orElse: () => throw StateError('Automatic proxy selector is unavailable'),
    );
    final manual = group.items.firstWhere(
      (item) =>
          item.isVisible &&
          item.tag != auto.tag &&
          !const {'selector', 'urltest', 'direct', 'block', 'dns', 'balancer'}.contains(item.type),
      orElse: () => throw StateError('No manual proxy is available for R17'),
    );
    await container.read(proxiesOverviewNotifierProvider.notifier).changeProxy(group.tag, manual.tag);
    await _verifyNativeManual(group.tag, manual.tag);
    await _verifyTraffic('r17-manual-before-refresh', expectedVpn: true);
    final generationBefore = core.authoritativeSessionSnapshot?.generation;
    if (generationBefore == null || generationBefore <= 0) {
      throw StateError('R17 connected generation is unavailable');
    }

    _event('r17_connected_refresh_started', {'manual_outbound_id': await safeId(manual.tag)});
    final connectedRefresh = await validation.refreshActiveRemoteProfile();
    await _until(
      () {
        final snapshot = core.authoritativeSessionSnapshot;
        return container.read(connectionNotifierProvider).valueOrNull is Connected &&
            core.currentState is CoreStarted &&
            snapshot?.provesConnected == true &&
            snapshot!.generation > generationBefore;
      },
      'R17 connected refresh readiness',
      _connectTimeout,
    );
    group = await _selectorGroup();
    await _verifyNativeManual(group.tag, manual.tag);
    await _verifyTraffic('r17-connected-refresh', expectedVpn: true);
    _event('r17_connected_refresh_passed', {
      ...connectedRefresh,
      'manual_outbound_preserved': true,
      'generation_advanced': true,
    });

    group = await _selectorGroup();
    final refreshedAuto = group.items.firstWhere(
      (item) => item.tag == auto.tag,
      orElse: () => throw StateError('Auto selector disappeared after R17 refresh'),
    );
    await container.read(proxiesOverviewNotifierProvider.notifier).changeProxy(group.tag, refreshedAuto.tag);
    await _verifyNativeSelector(group.tag, refreshedAuto.tag);
    await _verifyTraffic('task05-auto-after-profile-refresh', expectedVpn: true);
    final leaf = await _waitForConcreteLeaf(group.tag, refreshedAuto.tag);
    _event('task05_auto_after_profile_refresh_passed', {
      'selector_id': await safeId(refreshedAuto.tag),
      'runtime_outbound_id': await safeId(leaf.tag),
    });

    await _disconnectAndVerify('p03-r17');
    _event('p03_key_loss_started');
    _event('p03_key_loss_passed', await validation.runKeyLossCheckAndRestore());
  }

  Future<OutboundGroup> _selectorGroup() async {
    final group = await retryWhileTransient(
      () => container.read(proxiesOverviewNotifierProvider.future).timeout(const Duration(seconds: 20)),
      isTransient: (error) => error is ServiceNotRunning,
      timeout: const Duration(seconds: 30),
      beforeRetry: () => container.invalidate(proxiesOverviewNotifierProvider),
    );
    if (group == null) throw StateError('Proxy selector fixture is unavailable');
    return group;
  }

  Future<void> _verifyNativeManual(String groupTag, String selectedTag) async {
    final groups = await core.core.backgroundCommandClient
        .outboundsInfo(Empty())
        .first
        .timeout(const Duration(seconds: 8));
    final group = groups.items.firstWhere(
      (item) => item.tag == groupTag,
      orElse: () => throw StateError('Native selector group disappeared'),
    );
    if (group.selected != selectedTag) throw StateError('Requested manual selection was not applied');
    final system = await core.core.backgroundCommandClient.getSystemInfo(Empty()).timeout(const Duration(seconds: 8));
    // The selector above carries the exact key. SystemInfo only exposes its trimmed display name.
    if (system.currentOutbound != trimNativeTag(selectedTag)) {
      throw StateError('Manual selection differs from native runtime');
    }
  }

  Future<void> _verifyNativeSelector(String groupTag, String selectedTag) async {
    final groups = await core.core.backgroundCommandClient
        .outboundsInfo(Empty())
        .first
        .timeout(const Duration(seconds: 8));
    final group = groups.items.firstWhere(
      (item) => item.tag == groupTag,
      orElse: () => throw StateError('Native selector group disappeared'),
    );
    if (group.selected != selectedTag) throw StateError('Requested Auto selector was not applied');
  }

  Future<OutboundInfo> _waitForConcreteLeaf(String groupTag, String selectedTag) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    do {
      try {
        final groups = await core.core.backgroundCommandClient
            .outboundsInfo(Empty())
            .first
            .timeout(const Duration(seconds: 8));
        final group = groups.items.firstWhere(
          (item) => item.tag == groupTag,
          orElse: () => throw StateError('Native selector group disappeared after Auto traffic'),
        );
        if (group.selected != selectedTag) throw StateError('Native selector changed during Auto traffic');
        final system = await core.core.backgroundCommandClient
            .getSystemInfo(Empty())
            .timeout(const Duration(seconds: 8));
        final leaf = resolveRuntimeLeaf(groups, system.currentOutbound);
        if (leaf != null) return leaf;
      } on GrpcError {
        if (container.read(connectionNotifierProvider).valueOrNull is! Connected || core.currentState is! CoreStarted) {
          rethrow;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    } while (DateTime.now().isBefore(deadline));
    throw TimeoutException('Auto concrete native outbound after traffic', const Duration(seconds: 30));
  }

  Future<void> _runS06(String phase) async {
    _event('s06_started', {'phase': phase});
    final operation = notifier.toggleConnection();
    await _until(
      () {
        final app = container.read(connectionNotifierProvider).valueOrNull;
        return phase == 'app-connecting' ? app is Connecting : app is Connecting && core.currentState is CoreStarting;
      },
      'observable $phase',
      _connectTimeout,
    );
    _event('cancel_phase_observed', {'phase': phase, ..._state()});
    await notifier.abortConnection().timeout(_cleanupTimeout);
    try {
      await operation.timeout(_cleanupTimeout);
    } catch (error) {
      _event('superseded_connect_error', {'phase': phase, 'error_type': error.runtimeType.toString()});
    }
    await _ensureStopped('s06-$phase-cancel');
    final deadline = DateTime.now().add(_cancelObservation);
    while (DateTime.now().isBefore(deadline)) {
      final app = container.read(connectionNotifierProvider).valueOrNull;
      final snapshot = core.authoritativeSessionSnapshot;
      if (app is Connecting ||
          app is Connected ||
          core.currentState is CoreStarting ||
          core.currentState is CoreStarted ||
          snapshot?.provesConnected == true) {
        throw StateError('Late activation after $phase cancellation');
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    _event('no_late_activation', {'phase': phase, 'observed_seconds': _cancelObservation.inSeconds});
    await _connectAndVerify('s06-$phase-retry');
    await _verifyTraffic('s06-$phase-retry', expectedVpn: true);
    await _disconnectAndVerify('s06-$phase-retry');
    _event('s06_passed', {'phase': phase});
  }

  Future<void> _runS02() async {
    _event('s02_started');
    await _connectAndVerify('s02-first');
    await _verifyTraffic('s02-first', expectedVpn: true);
    await _disconnectAndVerify('s02-first');
    await _verifyTraffic('s02-direct', expectedVpn: false);
    await _connectAndVerify('s02-reconnect');
    await _verifyTraffic('s02-reconnect', expectedVpn: true);
    await _disconnectAndVerify('s02-final');
    _event('s02_passed');
  }

  Future<void> _connectAndVerify(String label) async {
    await notifier.toggleConnection().timeout(_connectTimeout);
    await _until(
      () {
        final app = container.read(connectionNotifierProvider).valueOrNull;
        final snapshot = core.authoritativeSessionSnapshot;
        return app is Connected && core.currentState is CoreStarted && snapshot?.provesConnected == true;
      },
      '$label connected',
      _connectTimeout,
    );
    _event('connected', {'label': label, ..._state()});
  }

  Future<void> _disconnectAndVerify(String label) async {
    await notifier.abortConnection().timeout(_cleanupTimeout);
    await _ensureStopped(label);
  }

  Future<void> _ensureStopped(String label) async {
    final app = container.read(connectionNotifierProvider).valueOrNull;
    if (app is Connected || app is Connecting || app is Disconnecting || core.currentState is! CoreStopped) {
      await notifier.abortConnection().timeout(_cleanupTimeout);
    }
    await _until(
      () {
        final current = container.read(connectionNotifierProvider).valueOrNull;
        final snapshot = core.authoritativeSessionSnapshot;
        return current is Disconnected &&
            core.currentState is CoreStopped &&
            snapshot?.provesConnected != true &&
            (snapshot == null ||
                snapshot.phase == VpnSessionPhase.idle ||
                snapshot.phase == VpnSessionPhase.disconnected ||
                snapshot.phase == VpnSessionPhase.failed);
      },
      '$label stopped',
      _cleanupTimeout,
    );
    _event('stopped', {'label': label, ..._state()});
  }

  Future<void> _verifyTraffic(String label, {required bool expectedVpn, bool fresh = false}) async {
    final snapshot = core.authoritativeSessionSnapshot;
    if (expectedVpn != (snapshot?.provesConnected == true)) {
      throw StateError('VPN ownership mismatch before $label traffic');
    }
    for (final raw in _trafficTargets) {
      var uri = Uri.parse(raw);
      if (fresh) {
        uri = uri.replace(queryParameters: {...uri.queryParameters, 'run': '${DateTime.now().microsecondsSinceEpoch}'});
      }
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      final stopwatch = Stopwatch()..start();
      try {
        final request = await client.getUrl(uri).timeout(const Duration(seconds: 15));
        if (fresh) request.followRedirects = false;
        final response = await request.close().timeout(const Duration(seconds: 15));
        if (fresh) {
          final body = await response
              .fold<List<int>>(<int>[], (bytes, chunk) {
                if (bytes.length + chunk.length > 8192) throw StateError('Unexpected HTTPS body size');
                return bytes..addAll(chunk);
              })
              .timeout(const Duration(seconds: 15));
          final matches = uri.host == 'speed.cloudflare.com'
              ? body.length == 4096
              : utf8.decode(body).contains('Success');
          if (response.statusCode != 200 || !matches) throw StateError('Unexpected HTTPS response');
        } else {
          await response.drain<void>().timeout(const Duration(seconds: 15));
        }
        if (response.statusCode < 200 || response.statusCode >= 400) {
          throw StateError('HTTPS status ${response.statusCode}');
        }
        traffic.add({
          'label': label,
          'target': '${uri.scheme}://${uri.host}${uri.path}',
          'expected_vpn': expectedVpn,
          'status': 'PASS',
          'http_status': response.statusCode,
          'elapsed_ms': stopwatch.elapsedMilliseconds,
        });
      } finally {
        client.close(force: true);
      }
    }
    _event('traffic_verified', {'label': label, 'expected_vpn': expectedVpn, 'checks': _trafficTargets.length});
  }

  Map<String, Object?> _state() {
    final app = container.read(connectionNotifierProvider).valueOrNull;
    final snapshot = core.authoritativeSessionSnapshot;
    return {
      'application': switch (app) {
        Disconnected() => 'disconnected',
        Connecting() => 'connecting',
        Connected() => 'connected',
        Disconnecting() => 'disconnecting',
        _ => 'unknown',
      },
      'core': switch (core.currentState) {
        CoreStopped() => 'stopped',
        CoreStarting() => 'starting',
        CoreStarted() => 'started',
        CoreStopping() => 'stopping',
      },
      'generation': snapshot?.generation,
      'native_phase': snapshot?.phase.name,
      'native_ready': snapshot?.provesConnected,
      'stop_source': snapshot?.stopSource.name,
    };
  }

  void _event(String name, [Map<String, Object?> details = const {}]) {
    events.add({'utc': DateTime.now().toUtc().toIso8601String(), 'event': name, ...details});
  }
}

String? _autoExclusionCountry(OutboundInfo item) {
  for (final value in [item.tag, item.tagDisplay]) {
    final runes = value.runes.toList(growable: false);
    for (var index = 0; index + 1 < runes.length; index++) {
      final first = runes[index];
      final second = runes[index + 1];
      if (first >= 0x1F1E6 && first <= 0x1F1FF && second >= 0x1F1E6 && second <= 0x1F1FF) {
        return String.fromCharCodes([first - 0x1F1E6 + 0x41, second - 0x1F1E6 + 0x41]);
      }
    }
  }
  return null;
}

Future<void> _until(FutureOr<bool> Function() predicate, String label, Duration timeout) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw TimeoutException(label, timeout);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _HarnessView());
  ProviderContainer? container;
  File? resultFile;
  final started = DateTime.now().toUtc();
  final result = <String, Object?>{
    'schema': 'zeon.android-runtime.v1',
    'source_sha': _sourceSha,
    'build_type': _buildType,
    'build_utc': _buildUtc,
    'started_utc': started.toIso8601String(),
  };
  try {
    if (!Platform.isAndroid || !_runtimeGuard || _buildType != 'android-runtime-validation') {
      throw StateError('Dedicated Android runtime build is required');
    }
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(_sourceSha) || _buildUtc.isEmpty) {
      throw StateError('Android runtime provenance is missing');
    }
    final directory = await getApplicationSupportDirectory();
    resultFile = File('${directory.path}/android-runtime-result.json');
    final scenarioFile = File('${directory.path}/android-runtime-scenario.txt');
    final scenario = await scenarioFile.exists() ? (await scenarioFile.readAsString()).trim() : 'legacy';
    if (!const {
      'legacy',
      'auto-exclusions',
      'subscription',
      'subscription-snapshot',
      'catalog-probe',
      'personal-tiers',
    }.contains(scenario)) {
      throw StateError('Unsupported Android runtime scenario');
    }
    result['scenario'] = scenario;
    if (scenario == 'personal-tiers' || scenario == 'catalog-probe') {
      result['phase'] = 'package';
      if ((await PackageInfo.fromPlatform()).packageName != 'com.zeon.hiddify.v170qa') {
        throw StateError('Isolated Android QA package required');
      }
      // Neither scenario should bootstrap an account or start a VPN.
      if (scenario == 'catalog-probe') {
        await runCatalogProbe(directory, result);
      } else {
        await runPersonalTiers(result).timeout(const Duration(minutes: 2));
      }
      result['verdict'] = 'PASS';
      return;
    }
    String? subscription;
    final snapshot = scenario == 'subscription-snapshot';
    if (scenario == 'subscription' || snapshot) {
      // Supplied only via run-as stdin, never a build flag, command argument or public file.
      final fixture = File('${directory.path}/android-runtime-subscription.txt');
      try {
        subscription = (await fixture.readAsString()).trim();
      } finally {
        if (await fixture.exists()) await fixture.delete();
      }
      if (snapshot) {
        // The production local importer handles both JSON documents and JSON lines.
        if (!subscription.startsWith('[') && !subscription.startsWith('{')) {
          throw StateError('Expected JSON subscription snapshot');
        }
      } else {
        subscription = canonicalizeZeonProfileUrl(subscription);
        final uri = Uri.tryParse(subscription);
        if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) throw StateError('Invalid subscription fixture');
      }
    }
    container = await bootstrapAndroidRuntimeHarness(Environment.prod).timeout(const Duration(minutes: 4));
    final appInfo = await container.read(appInfoProvider.future);
    final harness = _AndroidRuntimeHarness(container);
    result.addAll({
      'version': appInfo.version,
      'build_number': appInfo.buildNumber,
      'events': harness.events,
      'traffic': harness.traffic,
    });
    await harness.initialize(importing: subscription != null);
    if (subscription == null) {
      await harness.run(scenario);
    } else {
      await harness.runSubscription(subscription, directory, snapshot: snapshot);
    }
    result['verdict'] = 'PASS';
  } catch (error, stackTrace) {
    result.addAll({
      'verdict': 'FAIL',
      'error_type': error.runtimeType.toString(),
      if (result['scenario'] == 'personal-tiers') 'stack': stackTrace.toString().split('\n').take(8).toList(),
      if (!const {
        'subscription',
        'subscription-snapshot',
        'personal-tiers',
        'catalog-probe',
      }.contains(result['scenario'])) ...{
        'error': error.toString(),
        'stack': stackTrace.toString().split('\n').take(12).toList(),
      },
    });
    if (container != null) {
      try {
        await container.read(connectionNotifierProvider.notifier).abortConnection().timeout(_cleanupTimeout);
      } catch (_) {}
    }
  } finally {
    result['ended_utc'] = DateTime.now().toUtc().toIso8601String();
    result['duration_ms'] = DateTime.now().toUtc().difference(started).inMilliseconds;
    final json = '${const JsonEncoder.withIndent('  ').convert(result)}\n';
    await resultFile?.writeAsString(json, flush: true);
    stdout.writeln('ZEON_ANDROID_RUNTIME_RESULT=${jsonEncode(result)}');
  }
}
