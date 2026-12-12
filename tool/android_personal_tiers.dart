import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/app_info/app_info_provider.dart';
import 'package:zeon/core/device/android_watch_provider.dart';
import 'package:zeon/core/directories/directories_provider.dart';
import 'package:zeon/core/http_client/dio_http_client.dart';
import 'package:zeon/core/http_client/http_client_provider.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/logger/logger_controller.dart';
import 'package:zeon/core/model/environment.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/mobile/data/mobile_conn_link_import_service.dart';
import 'package:zeon/features/mobile/data/mobile_sensitive_storage.dart';
import 'package:zeon/features/mobile/data/stable_device_id_service.dart';
import 'package:zeon/features/profile/data/profile_data_providers.dart';
import 'package:zeon/features/profile/data/subscription_url_policy.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/features/profile/personal/personal_sync.dart';
import 'package:zeon/zeoncore/zeon_core_service_provider.dart';

import 'android_personal_protocols.dart';

const _url = 'https://$canonicalZeonProfileHost/open/qa-personal-tiers';
const _personal = 'vless://00000000-0000-4000-8000-000000000002@personal.example.org:443#QA-Home';

// No real transport or account. Only the parser's expected download is allowed.
class _FixtureClient implements DioHttpClient {
  @override
  String userAgent = 'ZEON-test';
  late String body;
  int downloads = 0;
  static const owner = 450001;
  static const device = 'android_qa_offline_only';
  static const assignmentId = '11111111-1111-4111-8111-111111111111';
  static const config = 'vless://00000000-0000-4000-8000-000000000003@service.example.org:443#QA-Service';
  static const extra = 'vless://00000000-0000-4000-8000-000000000004@extra.example.org:443#QA-Extra';
  bool assigned = true;
  bool wrongOwner = false;
  bool unavailable = false;
  bool legacy = false;
  int syncCalls = 0;
  List<Map<String, dynamic>> commands = [];
  final decisions = <Map<String, dynamic>>[];
  late String token;

  void request(int number, String action, {String? target, bool expired = false}) {
    commands = [
      {
        'id': '22222222-2222-4222-8222-22222222222$number',
        'action': action,
        'expires_at': DateTime.now().toUtc().add(Duration(minutes: expired ? -1 : 5)).toIso8601String(),
        if (target != null) 'target_id': target,
        if (action == 'add') 'config': extra,
      },
    ];
  }

  Response<T> api<T>(String url, Map<String, String>? headers, Map<String, dynamic> data) {
    if (headers?['Authorization'] != 'Bearer $token' || unavailable) throw const HttpException('No API response');
    return Response<T>(
      requestOptions: RequestOptions(path: url),
      statusCode: 200,
      data: <String, dynamic>{'ok': true, 'data': data} as T,
    );
  }

  @override
  Future<Response<T>> get<T>(
    String url, {
    CancelToken? cancelToken,
    String? userAgent,
    ({String username, String password})? credentials,
    Map<String, String>? headers,
    bool proxyOnly = false,
    bool directOnly = false,
    bool disableRetry = false,
    String? operation,
    bool allowVpnRecovery = true,
  }) async {
    if (Uri.parse(url).path != '/api/v1/personal-servers/sync' || !disableRetry || allowVpnRecovery) {
      throw StateError('Unexpected GET');
    }
    syncCalls++;
    if (legacy) {
      final options = RequestOptions(path: url);
      throw DioException.badResponse(
        statusCode: 401,
        requestOptions: options,
        response: Response<Object>(
          requestOptions: options,
          statusCode: 401,
          data: {
            'error': {'message': 'Valid x-api-key header is required.'},
          },
        ),
      );
    }
    return api<T>(url, headers, {
      'user_id': wrongOwner ? owner + 1 : owner,
      'device_id': device,
      'assignments': [
        if (assigned) {'id': assignmentId, 'config': config},
      ],
      'requests': commands,
    });
  }

  @override
  Future<Response<T>> post<T>(
    String url, {
    dynamic data,
    CancelToken? cancelToken,
    String? userAgent,
    ({String username, String password})? credentials,
    Map<String, String>? headers,
    bool proxyOnly = false,
    bool directOnly = false,
    bool disableRetry = false,
    String? operation,
    bool allowVpnRecovery = true,
  }) async {
    final id = commands.single['id'];
    if (Uri.parse(url).path != '/api/v1/personal-servers/requests/$id/decision' || !disableRetry || allowVpnRecovery) {
      throw StateError('Unexpected POST');
    }
    final body = data as Map<String, dynamic>;
    final reply = api<T>(url, headers, {'id': id, 'decision': body['decision']});
    decisions.add(body);
    commands = [];
    return reply;
  }

  @override
  Future<Response<dynamic>> download(
    String url,
    String path, {
    CancelToken? cancelToken,
    String? userAgent,
    ({String username, String password})? credentials,
    Map<String, String>? headers,
    bool proxyOnly = false,
    bool directOnly = false,
    bool disableRetry = false,
    String? operation,
  }) async {
    if (url != _url || !directOnly || proxyOnly) throw StateError('Unexpected download');
    await File(path).writeAsString(body);
    downloads++;
    return Response(
      requestOptions: RequestOptions(path: url),
      statusCode: HttpStatus.ok,
      headers: Headers(),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Offline validation');
}

List<Map<String, dynamic>> _nodes(String content) =>
    ((jsonDecode(content) as Map)['outbounds'] as List).cast<Map<String, dynamic>>();

Future<void> runPersonalTiers(Map<String, Object?> result) async {
  result['phase'] = 'initialization';
  LoggerController.preInit();
  final client = _FixtureClient();
  final container = ProviderContainer(
    overrides: [environmentProvider.overrideWithValue(Environment.prod), httpClientProvider.overrideWithValue(client)],
  );
  try {
    await container.read(appDirectoriesProvider.future);
    final info = await container.read(appInfoProvider.future);
    result['version'] = info.version;
    result['build_number'] = info.buildNumber;
    await container.read(androidWatchProvider.future);
    final prefs = await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    result['phase'] = 'empty_install';
    final source = container.read(profileDataSourceProvider);
    final store = container.read(profileConfigStoreProvider);
    final before = await store.readPersonal();
    if (prefs.containsKey(MobileConnLinkImportService.prefUserId) ||
        before.sources.isNotEmpty ||
        before.outbounds.isNotEmpty ||
        await source.watchProfilesCount().first != 0) {
      throw StateError('Clean QA install required');
    }
    result['phase'] = 'core';
    final repo = await container.read(profileRepositoryProvider.future);
    await container.read(zeonCoreServiceProvider).init();
    final service = container.read(personalServiceProvider);
    final events = <Map<String, Object?>>[];
    result['events'] = events;
    late String profileId;
    late File runtime;
    for (final (index, paid) in [false, true, false].indexed) {
      result['phase'] = 'upsert_$index';
      final host = 'managed-$index.example.org';
      client.body = jsonEncode({
        'ok24_meta': {
          'status': paid ? 'active' : 'inactive',
          'expires_at': DateTime.now().toUtc().add(Duration(days: paid ? 30 : -1)).toIso8601String(),
        },
        'outbounds': [
          {
            'type': 'vless',
            'tag': 'Managed-$index',
            'server': host,
            'server_port': 443,
            'uuid': '00000000-0000-4000-8000-000000000001',
          },
        ],
      });
      final update = await repo
          .upsertRemote(_url, directOnly: true, disableRetry: true, syncManagedRouting: false)
          .run();
      if (update.isLeft() || client.downloads != index + 1) throw StateError('Import failed');
      result['phase'] = 'profile_$index';
      final row = await source.getByUrl(_url);
      if (row == null ||
          !row.active ||
          row.expire?.isAfter(DateTime.now()) != paid ||
          await source.watchProfilesCount().first != 1) {
        throw StateError('Unexpected subscription');
      }
      if (index == 0) {
        profileId = row.id;
        // Open once. Both personal changes and remote refreshes must update this file themselves.
        runtime = await store.createRuntimeConnectionFile(profileId);
        result['phase'] = 'prepare';
        final draft = await service.prepare(const [], _personal);
        if ((await store.readPersonal()).sources.isNotEmpty || _nodes(await runtime.readAsString()).length != 1) {
          throw StateError('Preview wrote data');
        }
        result['phase'] = 'commit';
        await service.commit(draft);
      }
      result['phase'] = 'pool_$index';
      final saved = await store.readPersonal();
      final pool = _nodes(await runtime.readAsString());
      final personal = pool.where((n) => n['tag'] == personalServerTag('QA-Home'));
      if (row.id != profileId ||
          _nodes(await store.read(profileId)).single['server'] != host ||
          saved.sources.length != 1 ||
          saved.outbounds.single['server'] != 'personal.example.org' ||
          pool.length != 2 ||
          pool.where((n) => n['server'] == host).length != 1 ||
          personal.single['server'] != 'personal.example.org') {
        throw StateError('Unexpected pool');
      }
      events.add({
        'tier': paid ? 'paid' : 'free',
        'same_profile': true,
        'pool': pool.length,
        'personal': personal.length,
      });
    }
    await _checkRemote(container, client, runtime, profileId, result);
    result['phase'] = 'delete_personal';
    await service.delete(await container.read(personalServersProvider.future), 0);
    final after = await store.readPersonal();
    if (after.sources.isNotEmpty ||
        after.outbounds.isNotEmpty ||
        _nodes(await runtime.readAsString()).single['server'] != 'managed-2.example.org') {
      throw StateError('Unexpected pool after deletion');
    }
    await runPersonalProtocolChecks(service, result);
    result['phase'] = 'cleanup';
    if ((await repo.deleteById(profileId, true).run()).isLeft() || await source.watchProfilesCount().first != 0) {
      throw StateError('Cleanup failed');
    }
    result['phase'] = 'done';
  } finally {
    container.dispose();
  }
}

Future<void> _checkRemote(
  ProviderContainer container,
  _FixtureClient client,
  File runtime,
  String profileId,
  Map<String, Object?> result,
) async {
  result['phase'] = 'remote_scope';
  final prefs = await container.read(sharedPreferencesProvider.future);
  const owner = _FixtureClient.owner;
  const device = _FixtureClient.device;
  await prefs.setString(MobileConnLinkImportService.prefUserId, '$owner');
  await prefs.setString(StableDeviceIdService.prefDeviceId, device);
  await prefs.setString(MobileConnLinkImportService.prefManagedProfileId, profileId);
  final storage = MobileSensitiveStorage(preferences: prefs);
  final claims = base64Url.encode(
    utf8.encode(
      jsonEncode({'user_id': owner, 'device_id': device, 'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 1800}),
    ),
  );
  client.token = 'offline.$claims.fixture';
  await storage.writeDeviceJwt(client.token);
  final sync = container.read(personalSyncProvider.notifier);
  PersonalSyncState state() => container.read(personalSyncProvider);
  Future<void> pool({required bool assigned, bool personal = true, bool extra = false}) async {
    final hosts = _nodes(await runtime.readAsString()).map((s) => s['server']).toList();
    final expected = [
      'managed-2.example.org',
      if (personal) 'personal.example.org',
      if (assigned) 'service.example.org',
      if (extra) 'extra.example.org',
    ];
    if (hosts.length != expected.length || !expected.every(hosts.contains)) throw StateError('Incorrect pool');
  }

  result['phase'] = 'assignment';
  await sync.refresh();
  if (state().error != null || state().managedNames.single != 'QA-Service') throw StateError('Assignment failed');
  await pool(assigned: true);
  await sync.refresh();
  await pool(assigned: true);
  result['phase'] = 'wrong_owner';
  client
    ..wrongOwner = true
    ..assigned = false;
  await sync.refresh();
  if (state().error == null) throw StateError('Cross-account response accepted');
  await pool(assigned: true);
  client
    ..wrongOwner = false
    ..assigned = true;
  final store = container.read(profileConfigStoreProvider);
  await prefs.setString(MobileConnLinkImportService.prefUserId, '${owner + 1}');
  await store.refreshRuntimeConnectionFileIfExists(profileId);
  await pool(assigned: false);
  await prefs.setString(MobileConnLinkImportService.prefUserId, '$owner');
  await store.refreshRuntimeConnectionFileIfExists(profileId);
  await pool(assigned: true);
  result['phase'] = 'support_refusal';
  client.request(1, 'list', expired: true);
  await sync.refresh();
  if (state().requests.isNotEmpty) throw StateError('Expired request');
  client.request(2, 'list');
  await sync.refresh();
  await sync.decide(state().requests.single);
  if (jsonEncode(client.decisions.single) != '{"decision":"declined"}') throw StateError('Unexpected export');
  result['phase'] = 'support_list';
  client.request(3, 'list');
  await sync.refresh();
  final read = state().requests.single;
  final list = await sync.preview(read);
  if (list.servers.length != 1 || client.decisions.length != 1) throw StateError('Premature export');
  await sync.decide(read, approval: list);
  final row = (client.decisions.last['servers'] as List).single as Map;
  if (row.length != 5 ||
      row['host'] != 'personal.example.org' ||
      row['name'] != 'QA-Home' ||
      row['port'] != 443 ||
      row['protocol'] != 'vless' ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(row['id'] as String) ||
      jsonEncode(client.decisions).contains('00000000-0000')) {
    throw StateError('Unsafe export');
  }
  var replayed = false;
  try {
    await sync.decide(read, approval: list);
    replayed = true;
  } on FormatException {
    /* expired */
  }
  if (replayed || client.decisions.length != 2) throw StateError('Request replay');
  result['phase'] = 'support_add';
  client.request(4, 'add');
  await sync.refresh();
  final add = state().requests.single;
  final addPreview = await sync.preview(add);
  await pool(assigned: true);
  await sync.decide(add, approval: addPreview);
  await pool(assigned: true, extra: true);
  result['phase'] = 'support_delete';
  client.request(5, 'delete', target: row['id'] as String);
  await sync.refresh();
  final remove = state().requests.single;
  final confirmation = await sync.preview(remove);
  if (confirmation.servers.single.host != 'personal.example.org') throw StateError('Wrong target');
  client.unavailable = true;
  try {
    await sync.decide(remove, approval: confirmation);
  } on HttpException {
    /* no ack */
  }
  await pool(assigned: true, extra: true);
  client.unavailable = false;
  await sync.decide(remove, approval: confirmation);
  await pool(assigned: true, personal: false, extra: true);
  result['phase'] = 'revoke';
  client.assigned = false;
  await sync.refresh();
  if (state().managedNames.isNotEmpty || state().error != null) throw StateError('Revocation failed');
  await pool(assigned: false, personal: false, extra: true);
  result['phase'] = 'legacy_api';
  final attempts = client.syncCalls;
  client.legacy = true;
  await sync.refresh();
  await sync.refresh();
  if (state().error != null || client.syncCalls != attempts + 1) throw StateError('Unsupported API retried');
  await pool(assigned: false, personal: false, extra: true);
  result['remote'] = {
    'legacy_compatible': true,
    'assign': true,
    'owner_isolated': true,
    'decline': true,
    'metadata_only': true,
    'replay_blocked': true,
    'approved_add': true,
    'delete_requires_ack': true,
    'approved_delete': true,
    'revoke': true,
  };
  await storage.deleteDeviceJwt();
  await prefs.remove(MobileConnLinkImportService.prefManagedProfileId);
  await prefs.remove(MobileConnLinkImportService.prefUserId);
  await prefs.remove(StableDeviceIdService.prefDeviceId);
}
