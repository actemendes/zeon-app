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
import 'package:zeon/features/profile/data/profile_data_providers.dart';
import 'package:zeon/features/profile/data/subscription_url_policy.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/zeoncore/zeon_core_service_provider.dart';

const _url = 'https://$canonicalZeonProfileHost/open/qa-personal-tiers';
const _personal = 'vless://00000000-0000-4000-8000-000000000002@personal.example.org:443#QA-Home';

// No real transport or account. Only the parser's expected download is allowed.
class _FixtureClient implements DioHttpClient {
  @override
  String userAgent = 'ZEON-test';
  late String body;
  int downloads = 0;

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
    result['phase'] = 'delete_personal';
    await service.delete(await container.read(personalServersProvider.future), 0);
    final after = await store.readPersonal();
    if (after.sources.isNotEmpty ||
        after.outbounds.isNotEmpty ||
        _nodes(await runtime.readAsString()).single['server'] != 'managed-2.example.org') {
      throw StateError('Unexpected pool after deletion');
    }
    result['phase'] = 'cleanup';
    if ((await repo.deleteById(profileId, true).run()).isLeft() || await source.watchProfilesCount().first != 0) {
      throw StateError('Cleanup failed');
    }
    result['phase'] = 'done';
  } finally {
    container.dispose();
  }
}
