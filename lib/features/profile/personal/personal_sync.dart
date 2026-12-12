import 'dart:async';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/core/security/secure_storage_mutex.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/profile/data/profile_config_store.dart';
import 'package:zeon/features/profile/data/subscription_url_policy.dart';
import 'package:zeon/features/profile/model/profile_entity.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/personal/personal_api.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';

final personalSyncProvider = StateNotifierProvider<PersonalSync, PersonalSyncState>(PersonalSync.new);

final class PersonalSyncState {
  const PersonalSyncState({this.requests = const [], this.managedNames = const [], this.busy = false, this.error});
  final List<SupportRequest> requests;
  final List<String> managedNames;
  final bool busy;
  final String? error;
}

final class SupportPreview {
  SupportPreview._(this._scope, this._request, this._current, this.servers, {int? index, PersonalDraft? draft})
    : _index = index,
      _draft = draft;
  final PersonalScope _scope;
  final SupportRequest _request;
  final List<PersonalServer> _current;
  final List<PersonalServer> servers;
  final int? _index;
  final PersonalDraft? _draft;
}

// A support ID is not a row number or a hash that can be used to guess a
// password. It changes on any edit and cannot be reused across accounts.
Future<List<String>> _opaqueIds(PersonalScope scope, List<PersonalServer> servers) async {
  if (servers.isEmpty) return const [];
  const storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
      storageCipherAlgorithm: StorageCipherAlgorithm.AES_GCM_NoPadding,
    ),
  );
  const keyName = 'personal_support_hmac_v1';
  final key = await SecureStorageMutex.protect(() async {
    final encoded = await storage.read(key: keyName);
    if (encoded != null) return SecretKey(base64Decode(encoded));
    final created = SecretKeyData.random(length: 32);
    await storage.write(key: keyName, value: base64Encode(created.bytes));
    return created;
  });
  final algorithm = Hmac.sha256();
  return Future.wait(
    servers.map((s) async {
      final message = jsonEncode([scope.userId, scope.deviceId, scope.profileId, s.source]);
      final mac = await algorithm.calculateMac(utf8.encode(message), secretKey: key);
      return mac.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    }),
  );
}

class PersonalSync extends StateNotifier<PersonalSyncState> {
  PersonalSync(this.ref) : super(const PersonalSyncState());
  final Ref ref;
  PersonalScope? _owner;
  Timer? _expiry;
  bool _running = false;

  PersonalScope? _scope() {
    if (!mounted || kIsWeb) return null;
    final prefs = ref.read(sharedPreferencesProvider).valueOrNull;
    if (prefs == null) return null;
    final scope = managedPersonalScope(prefs);
    final active = ref.read(activeProfileProvider).valueOrNull;
    if (active is! RemoteProfileEntity || active.id != scope?.profileId || !isZeonSubscriptionUrl(active.url)) {
      return null;
    }
    return scope;
  }

  void _checkOwner() {
    final scope = _scope();
    if (_owner == scope) return;
    _owner = scope;
    ref.invalidate(managedPersonalServersProvider);
    _expiry?.cancel();
    state = const PersonalSyncState();
  }

  void _update({List<SupportRequest>? requests, List<String>? names, String? error}) {
    _expiry?.cancel();
    final now = DateTime.now();
    final pending = (requests ?? state.requests).where((r) => r.expiresAt.isAfter(now)).toList()
      ..sort((a, b) => a.expiresAt.compareTo(b.expiresAt));
    state = PersonalSyncState(
      requests: List.unmodifiable(pending),
      managedNames: names ?? state.managedNames,
      busy: _running,
      error: error,
    );
    if (pending.isNotEmpty) {
      _expiry = Timer(pending.first.expiresAt.difference(now), () => _update(error: state.error));
    }
  }

  Future<void> refresh() async {
    _checkOwner();
    final scope = _owner;
    if (scope == null || _running) return;
    _running = true;
    _update();
    bool current() => mounted && _owner == scope && _scope() == scope;
    String? error;
    try {
      final previous = await ref.read(managedPersonalServersProvider.future);
      if (!current()) return;
      _update(names: [for (final s in previous) s.name]);
      final snapshot = await ref.read(personalApiProvider).sync(scope, current);
      if (!current()) return;
      _update(requests: snapshot.requests);
      await ref
          .read(personalServiceProvider)
          .replaceManaged(
            userId: scope.userId,
            deviceId: scope.deviceId,
            profileId: scope.profileId,
            assignments: snapshot.assignments,
          );
      if (!current()) return;
      final managed = await ref.read(managedPersonalServersProvider.future);
      if (current()) _update(names: [for (final s in managed) s.name]);
    } catch (e) {
      // Older ZEON deployments do not serve this optional API. A transport
      // failure is never an empty snapshot and never affects manual servers.
      if (e is! DioException || e.response?.statusCode != 404) {
        error = 'Не удалось обновить данные ZEON.';
      }
    } finally {
      _finish(scope, error);
    }
  }

  void _finish(PersonalScope scope, String? error) {
    _running = false;
    if (!mounted) return;
    _checkOwner();
    if (_owner != scope && _owner != null) {
      unawaited(refresh());
    } else if (_owner == scope) {
      _update(error: error);
    }
  }

  bool _valid(PersonalScope scope, SupportRequest request) =>
      mounted &&
      _owner == scope &&
      _scope() == scope &&
      request.expiresAt.isAfter(DateTime.now()) &&
      state.requests.any(request.matches);

  static const _stale = FormatException('Запрос устарел. Обновите список.');
  static const _changed = FormatException('Список изменился. Откройте запрос заново.');

  Future<SupportPreview> preview(SupportRequest request) async {
    final scope = _owner;
    if (scope == null || !_valid(scope, request)) throw _stale;
    final rows = List<PersonalServer>.unmodifiable(await ref.read(personalServersProvider.future));
    final SupportPreview result;
    switch (request.action) {
      case SupportAction.list:
        result = SupportPreview._(scope, request, rows, rows);
      case SupportAction.delete:
        final ids = await _opaqueIds(scope, rows);
        final index = ids.indexOf(request.targetId!);
        if (index == -1) throw const FormatException('Сервер изменён или уже удалён.');
        result = SupportPreview._(scope, request, rows, List.unmodifiable([rows[index]]), index: index);
      case SupportAction.add:
        if (PersonalServer.parse(request.config!).length != 1) throw const FormatException('Нужен один сервер.');
        final draft = await ref.read(personalServiceProvider).prepare(rows, request.config!);
        result = SupportPreview._(scope, request, rows, List.unmodifiable([draft.server(0)]), draft: draft);
    }
    if (!_valid(scope, request)) throw _stale;
    return result;
  }

  Future<void> decide(SupportRequest request, {SupportPreview? approval}) async {
    final scope = _owner;
    if (_running || scope == null || !_valid(scope, request)) throw _stale;
    if (approval != null && (approval._scope != scope || !request.matches(approval._request))) throw _stale;
    _running = true;
    _update();
    bool current() => _valid(scope, request);
    var accepted = false;
    try {
      final body = <String, dynamic>{'decision': approval == null ? 'declined' : 'approved'};
      if (approval != null) {
        final before = approval._current;
        if (request.action == SupportAction.list) {
          final ids = await _opaqueIds(scope, before);
          body['servers'] = [
            for (final (i, server) in before.indexed)
              {
                'id': ids[i],
                'name': server.name,
                'host': server.host,
                'port': server.port,
                'protocol': server.protocol,
              },
          ];
        } else if (ref.read(connectionNotifierProvider).valueOrNull?.isSwitching ?? false) {
          throw const FormatException('Дождитесь переключения VPN.');
        }
        final latest = await ref.read(personalServersProvider.future);
        if (!listEquals(before.map((s) => s.source).toList(), latest.map((s) => s.source).toList())) throw _changed;
      }
      if (!current()) throw _stale;
      // No local mutation on refusal, timeout, replay or failed authorization.
      await ref.read(personalApiProvider).decide(scope, request, body, current);
      accepted = true;
      if (!current()) throw _stale;
      if (approval != null && request.action != SupportAction.list) {
        final service = ref.read(personalServiceProvider);
        if (request.action == SupportAction.delete) {
          await service.delete(approval._current, approval._index!, canApply: current);
        } else {
          await service.commit(approval._draft!, canApply: current);
        }
      }
    } finally {
      if (accepted && mounted) _update(requests: state.requests.where((r) => r.id != request.id).toList());
      _finish(scope, null);
    }
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }
}
