import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/profile/data/profile_config_store.dart';
import 'package:zeon/features/profile/data/profile_data_providers.dart';
import 'package:zeon/features/profile/data/subscription_url_policy.dart';
import 'package:zeon/features/profile/model/profile_entity.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/personal/personal_outbound_guard.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/proxy/data/proxy_selection_persistence.dart';
import 'package:zeon/zeoncore/zeon_core_service_provider.dart';

final personalServiceProvider = Provider(PersonalServersService.new);

bool _ownsProfile(ProfileEntity? active, ManagedPersonalScope scope) =>
    active is RemoteProfileEntity && active.active && active.id == scope.profileId && isZeonSubscriptionUrl(active.url);

// Read-only summaries. The editor and support inventory use only personalServersProvider.
final managedPersonalServersProvider = FutureProvider.autoDispose<List<ManagedPersonalServer>>((ref) async {
  if (kIsWeb) return const [];
  final prefs = ref.watch(sharedPreferencesProvider).valueOrNull;
  if (prefs == null) return const [];
  final scope = managedPersonalScope(prefs);
  if (scope == null) return const [];
  final active = ref.watch(activeProfileProvider).valueOrNull;
  if (!_ownsProfile(active, scope)) return const [];
  final saved = await ref.watch(profileConfigStoreProvider).readManagedPersonal(scope);
  if (saved == null) return const [];
  return [
    for (final node in saved.outbounds)
      (
        name: (node['tag'] as String).substring(managedPersonalServerPrefix.length).split('§').first.trim(),
        tag: node['tag'] as String,
        host: node['server'] as String,
        port: node['server_port'] as int,
        protocol: node['type'] as String,
      ),
  ];
});

// Read directly from storage. The editor invalidates this list after a
// successful write, so the list must not depend on the editor itself.
final personalServersProvider = FutureProvider.autoDispose<List<PersonalServer>>((ref) async {
  if (kIsWeb) return const [];
  final store = ref.watch(profileConfigStoreProvider);
  await ref.watch(profileRepositoryProvider.future);
  final saved = await store.readPersonal();
  return [for (final source in saved.sources) PersonalServer.parse(source).single];
});

List<PersonalServer> mergePersonalServers(
  List<PersonalServer> current,
  List<PersonalServer> incoming, {
  int? replaceIndex,
}) {
  if (replaceIndex != null && incoming.length != 1) {
    throw const FormatException('Для замены вставьте конфигурацию одного сервера.');
  }
  final result = [...current];
  if (replaceIndex != null) result.removeAt(replaceIndex);
  final ids = result.map((s) => s.identity).toSet();
  final names = result.map((s) => s.name.toLowerCase()).toSet();
  for (final server in incoming) {
    if (!ids.add(server.identity)) {
      if (replaceIndex != null) throw const FormatException('Такой сервер уже есть в личном профиле.');
      continue;
    }
    var candidate = server;
    for (var counter = 2; !names.add(candidate.name.toLowerCase()); counter++) {
      if (replaceIndex != null) throw const FormatException('Это название занято. Введите другое.');
      final suffix = ' ($counter)';
      final prefix = String.fromCharCodes(server.name.runes.take(PersonalServer.maxNameLength - suffix.length));
      candidate = server.renamed('$prefix$suffix');
    }
    result.insert(replaceIndex ?? result.length, candidate);
  }
  if (result.length > PersonalServer.maxServers) throw const FormatException('В профиле может быть до 100 серверов.');
  if (replaceIndex == null && result.length == current.length) {
    throw const FormatException('Эти серверы уже есть в личном профиле.');
  }
  if (result.fold<int>(0, (n, s) => n + utf8.encode(s.source).length) > 1024 * 1024) {
    throw const FormatException('Объём конфигураций превышает 1 МБ. Удалите ненужные серверы.');
  }
  return result;
}

/// Only the edited server(s) are visible in the review sheet. No subscription
/// data is read here, and nothing is persisted until the user confirms.
final class PersonalDraft {
  PersonalDraft._(this._previous, this._next, this._outbounds, this.editedIndex, this.skipped);

  final List<PersonalServer> _previous;
  final List<PersonalServer> _next;
  final List<Map<String, dynamic>> _outbounds;
  final int? editedIndex;
  final int skipped;

  int get count => editedIndex == null ? _next.length - _previous.length : 1;
  int _index(int row) {
    RangeError.checkValidIndex(row, this, 'row', count);
    return (editedIndex ?? _previous.length) + row;
  }

  PersonalServer server(int row) => _next[_index(row)];

  String parameters(int row) {
    final node = _outbounds[_index(row)];
    return const JsonEncoder.withIndent('  ').convert({...node, 'tag': server(row).name});
  }

  String protocol(int row) {
    final node = _outbounds[_index(row)];
    final tls = node['tls'];
    final transport = node['transport'];
    final parts = [
      server(row).protocol.toUpperCase(),
      if (transport is Map && transport['type'] is String) (transport['type'] as String).toUpperCase(),
      if (tls is Map && tls['enabled'] == true)
        if (tls['reality'] is Map && (tls['reality'] as Map)['enabled'] == true) 'Reality' else 'TLS',
    ];
    return parts.join(' · ');
  }

  PersonalDraft renamed(int row, String name) {
    final index = _index(row);
    final updated = server(row).renamed(name);
    final next = mergePersonalServers(_next, [updated], replaceIndex: index);
    final nodes = [..._outbounds];
    nodes[index] = {...nodes[index], 'tag': personalServerTag(updated.name)};
    return PersonalDraft._(_previous, next, nodes, editedIndex, skipped);
  }
}

class PersonalServersService {
  PersonalServersService(this.ref);

  final Ref ref;
  bool _busy = false;

  /// Replace only the authenticated account service's assignments. An empty
  /// snapshot revokes them. A failed or stale sync must never edit local rows.
  Future<bool> replaceManaged({
    required int userId,
    required String deviceId,
    required String profileId,
    required List<({String id, String config})> assignments,
  }) async {
    if (_busy) throw StateError('Personal server update in progress');
    _busy = true;
    try {
      final scope = (userId: userId, deviceId: deviceId, profileId: profileId);
      final prefs = ref.read(sharedPreferencesProvider).requireValue;
      final store = ref.read(profileConfigStoreProvider);
      final active = await ref.read(activeProfileProvider.future);
      bool current() =>
          managedPersonalScope(prefs) == scope && _ownsProfile(ref.read(activeProfileProvider).valueOrNull, scope);
      if (!_ownsProfile(active, scope) || !current()) throw StateError('Personal server owner changed');
      const invalid = FormatException('Некорректная выдача личных серверов.');
      if (assignments.length > 20) throw invalid;
      final sorted = [...assignments]..sort((a, b) => a.id.compareTo(b.id));
      final idFormat = RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
      final ids = <String>{};
      var bytes = 0;
      for (final item in sorted) {
        bytes += utf8.encode(item.config).length;
        if (!idFormat.hasMatch(item.id) || !ids.add(item.id) || bytes > 1024 * 1024) throw invalid;
      }
      final saved = await store.readManagedPersonal(scope);
      final content = jsonEncode([
        for (final entry in sorted) [entry.id, entry.config],
      ]);
      final revision = base64UrlEncode((await Sha256().hash(utf8.encode(content))).bytes);
      if (!current()) throw StateError('Personal server owner changed');
      if (saved?.revision == revision || (saved == null && sorted.isEmpty && !await store.hasManagedPersonalCache())) {
        return false;
      }
      final records = <PersonalServer>[];
      final idByIdentity = <String, String>{};
      for (final item in sorted) {
        final parsed = PersonalServer.parse(item.config);
        if (parsed.length != 1) throw invalid;
        records.add(parsed.single);
        idByIdentity.putIfAbsent(parsed.single.identity, () => item.id);
      }
      final servers = records.isEmpty ? <PersonalServer>[] : mergePersonalServers(const [], records);
      final nodes = await _validatedOutbounds(servers);
      for (var i = 0; i < nodes.length; i++) {
        final server = servers[i];
        nodes[i]['tag'] = managedPersonalServerTag(server.name, idByIdentity[server.identity]!);
      }
      if (!current() || (ref.read(connectionNotifierProvider).valueOrNull?.isSwitching ?? false)) {
        throw StateError('Personal server update superseded');
      }
      await store.writeManagedPersonal(scope, (revision: revision, outbounds: nodes));
      try {
        await store.refreshRuntimeConnectionFileIfExists(profileId);
      } catch (_) {
        if (current()) {
          await store.writeManagedPersonal(scope, saved ?? (revision: '', outbounds: const <Map<String, dynamic>>[]));
          await store.refreshRuntimeConnectionFileIfExists(profileId);
        }
        rethrow;
      } finally {
        ref.invalidate(managedPersonalServersProvider);
      }
      if (!current()) throw StateError('Personal server owner changed');
      await ProxySelectionPersistence(
        prefs,
      ).clearRemovedPersonalSelection(nodes.map((node) => node['tag'] as String), managed: true);
      if (current()) await ref.read(connectionNotifierProvider.notifier).restartForConfigChange(active);
      return true;
    } finally {
      _busy = false;
    }
  }

  Future<List<Map<String, dynamic>>> _validatedOutbounds(List<PersonalServer> servers) async {
    if (servers.isEmpty) return const [];
    final core = ref.read(zeonCoreServiceProvider);
    final input = servers.map((server) => server.coreInput).join('\n');
    const failure = FormatException('Ядро не приняло конфигурацию. Проверьте параметры сервера.');
    // Parse only. Opening a preview must not change the running VPN's options.
    final result = await core.validateConfigContent(input, false).run();
    final config = result.getOrElse((_) => throw failure);
    final dynamic decoded;
    try {
      decoded = jsonDecode(config);
    } catch (_) {
      throw failure;
    }
    if (decoded is! Map || decoded['outbounds'] is! List) throw failure;
    final nodes = (decoded['outbounds'] as List).whereType<Map<String, dynamic>>().toList();
    // The core skips unsupported URI lines. Only persist an entire batch of
    // validated endpoints, in input order, without groups or external detours.
    const types = {'vless', 'vmess', 'trojan', 'shadowsocks', 'hysteria2', 'hysteria'};
    if (nodes.length != servers.length ||
        nodes.any(
          (o) =>
              !types.contains(o['type']) ||
              o['server'] is! String ||
              o['server_port'] is! int ||
              (o['detour'] ?? '') != '',
        )) {
      throw const FormatException('Ядро распознало не все серверы. Проверьте параметры каждого сервера.');
    }
    for (var i = 0; i < nodes.length; i++) {
      verifyPersonalOutbound(servers[i], nodes[i]);
    }
    return [
      for (var i = 0; i < nodes.length; i++) {...nodes[i], 'tag': personalServerTag(servers[i].name)},
    ];
  }

  Future<PersonalDraft> prepare(List<PersonalServer> current, String input, {int? editedIndex}) async {
    final incoming = PersonalServer.parse(input);
    final next = mergePersonalServers(current, incoming, replaceIndex: editedIndex);
    final skipped = editedIndex == null ? incoming.length - (next.length - current.length) : 0;
    final nodes = await _validatedOutbounds(next);
    return PersonalDraft._(current, next, nodes, editedIndex, skipped);
  }

  Future<PersonalBundle> _readCurrent(List<PersonalServer> current) async {
    final saved = await ref.read(profileConfigStoreProvider).readPersonal();
    if (saved.outbounds.length != current.length || !listEquals(saved.sources, current.map((s) => s.source).toList())) {
      ref.invalidate(personalServersProvider);
      throw const FormatException('Список изменился. Откройте его снова.');
    }
    return saved;
  }

  Future<PersonalDraft> inspect(List<PersonalServer> current, int index) async {
    final stored = await _readCurrent(current);
    return PersonalDraft._(current, current, stored.outbounds, index, 0);
  }

  Future<void> delete(List<PersonalServer> current, int index, {bool Function()? canApply}) async {
    final stored = await _readCurrent(current);
    final next = [...current]..removeAt(index);
    final nodes = [...stored.outbounds]..removeAt(index);
    await _save(current, next, nodes, canApply: canApply);
  }

  Future<void> commit(PersonalDraft draft, {bool Function()? canApply}) =>
      _save(draft._previous, draft._next, draft._outbounds, editedIndex: draft.editedIndex, canApply: canApply);

  Future<void> _save(
    List<PersonalServer> previous,
    List<PersonalServer> next,
    List<Map<String, dynamic>> outbounds, {
    int? editedIndex,
    bool Function()? canApply,
  }) async {
    if (_busy) throw const FormatException('Дождитесь сохранения.');
    _busy = true;
    try {
      final store = ref.read(profileConfigStoreProvider);
      final before = await _readCurrent(previous);
      final active = await ref.read(activeProfileProvider.future);
      if (ref.read(connectionNotifierProvider).valueOrNull?.isSwitching ?? false) {
        throw const FormatException('Дождитесь завершения переключения VPN.');
      }
      if (canApply != null && !canApply()) throw StateError('Stale personal action');
      await store.writePersonal((sources: next.map((s) => s.source).toList(), outbounds: outbounds));
      try {
        if (canApply != null && !canApply()) throw StateError('Stale personal action');
        if (active != null) await store.refreshRuntimeConnectionFileIfExists(active.id);
      } catch (_) {
        await store.writePersonal(before);
        if (active != null) await store.refreshRuntimeConnectionFileIfExists(active.id);
        rethrow;
      }
      try {
        if (next.length < previous.length || editedIndex != null) {
          final selection = ProxySelectionPersistence(ref.read(sharedPreferencesProvider).requireValue);
          await selection.clearRemovedPersonalSelection(
            next.map((s) => personalServerTag(s.name)),
            renamedFrom: editedIndex == null ? null : personalServerTag(previous[editedIndex].name),
            renamedTo: editedIndex == null ? null : personalServerTag(next[editedIndex].name),
          );
        }
      } finally {
        ref.invalidate(personalServersProvider);
      }
      if (active != null && ref.read(activeProfileProvider).valueOrNull?.id == active.id) {
        await ref.read(connectionNotifierProvider.notifier).restartForConfigChange(active);
      }
    } finally {
      _busy = false;
    }
  }
}
