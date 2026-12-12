import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/profile/data/profile_data_providers.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/proxy/data/proxy_selection_persistence.dart';
import 'package:zeon/features/settings/data/config_option_data_providers.dart';
import 'package:zeon/zeoncore/zeon_core_service_provider.dart';

final personalServiceProvider = Provider(PersonalServersService.new);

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

class PersonalServersService {
  PersonalServersService(this.ref);

  final Ref ref;
  bool _busy = false;

  Future<List<Map<String, dynamic>>> _validatedOutbounds(List<PersonalServer> servers) async {
    if (servers.isEmpty) return const [];
    final options = ref.read(configOptionRepositoryProvider).fullOptionsOverrided(null);
    final core = ref.read(zeonCoreServiceProvider);
    final input = servers.map((server) => server.coreInput).join('\n');
    const failure = FormatException('Ядро не приняло конфигурацию. Проверьте параметры сервера.');
    final result = await core
        .changeOptions(options.getOrElse((_) => throw failure))
        .flatMap((_) => core.validateConfigContent(input, false))
        .run();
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
    return [
      for (var i = 0; i < nodes.length; i++) {...nodes[i], 'tag': personalServerTag(servers[i].name)},
    ];
  }

  Future<void> save(List<PersonalServer> previous, List<PersonalServer> next, {int? editedIndex}) async {
    if (_busy) throw const FormatException('Дождитесь сохранения.');
    _busy = true;
    try {
      final store = ref.read(profileConfigStoreProvider);
      final before = await store.readPersonal();
      if (!listEquals(before.sources, previous.map((s) => s.source).toList())) {
        ref.invalidate(personalServersProvider);
        throw const FormatException('Список изменился. Откройте его снова.');
      }
      final outbounds = await _validatedOutbounds(next);
      final active = await ref.read(activeProfileProvider.future);
      if (ref.read(connectionNotifierProvider).valueOrNull?.isSwitching ?? false) {
        throw const FormatException('Дождитесь завершения переключения VPN.');
      }
      await store.writePersonal((sources: next.map((s) => s.source).toList(), outbounds: outbounds));
      try {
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
