import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' show TaskEither;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/connection/model/connection_status.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/mobile/data/mobile_conn_link_import_service.dart';
import 'package:zeon/features/mobile/data/stable_device_id_service.dart';
import 'package:zeon/features/profile/data/profile_config_store.dart';
import 'package:zeon/features/profile/data/profile_data_providers.dart';
import 'package:zeon/features/profile/data/profile_path_resolver.dart';
import 'package:zeon/features/profile/model/profile_entity.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/features/proxy/data/proxy_selection_persistence.dart';
import 'package:zeon/zeoncore/zeon_core_service.dart';
import 'package:zeon/zeoncore/zeon_core_service_provider.dart';

const _assignment = (
  id: '10000000-0000-4000-8000-000000000001',
  config: 'vless://00000000-0000-4000-8000-000000000002@service.example:443#Home',
);
const _local = 'vless://00000000-0000-4000-8000-000000000003@local.example:443#Home';
const _base = '{"outbounds":[{"server":"zeon.example","tag":"ZEON"}]}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;
  late SharedPreferences prefs;
  late ProfileConfigStore store;
  late PersonalServersService service;
  late File runtime;
  late _Connection connection;
  late _Core core;
  final local = PersonalServer.parse(_local);
  final tag = managedPersonalServerTag('Home', _assignment.id);

  Future<bool> sync(List<({String id, String config})> assignments) =>
      service.replaceManaged(userId: 12, deviceId: 'device-a', profileId: 'profile-a', assignments: assignments);

  Future<List<String>> tags(File file) async => ((jsonDecode(await file.readAsString()) as Map)['outbounds'] as List)
      .map((o) => (o as Map)['tag'] as String)
      .toList();

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      MobileConnLinkImportService.prefUserId: '12',
      MobileConnLinkImportService.prefManagedProfileId: 'profile-a',
      StableDeviceIdService.prefDeviceId: 'device-a',
    });
    prefs = await SharedPreferences.getInstance();
    final dir = await Directory.systemTemp.createTemp('zeon-managed-personal-');
    addTearDown(() => dir.delete(recursive: true));
    store = ProfileConfigStore(pathResolver: ProfilePathResolver(dir, dir), preferences: prefs);
    await store.init();
    await store.write('profile-a', _base);
    await store.writePersonal((
      sources: [local.single.source],
      outbounds: [
        {'type': 'vless', 'server': 'local.example', 'tag': personalServerTag('Home')},
      ],
    ));
    runtime = await store.createRuntimeConnectionFile('profile-a');
    core = _Core();
    connection = _Connection();
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((_) => prefs),
        profileConfigStoreProvider.overrideWithValue(store),
        activeProfileProvider.overrideWith(_Profile.new),
        zeonCoreServiceProvider.overrideWithValue(core),
        connectionNotifierProvider.overrideWith(() => connection),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);
    await container.read(connectionNotifierProvider.future);
    service = container.read(personalServiceProvider);
  });

  test('an assigned server survives refresh and revocation leaves manual rows and subscription untouched', () async {
    expect(await sync([]), isFalse);
    expect(await sync([_assignment]), isTrue);
    expect(await sync([_assignment]), isFalse);
    expect(core.calls, 1);
    expect(connection.restarts, 1);
    expect(await tags(runtime), ['ZEON', personalServerTag('Home'), tag]);
    expect(await store.read('profile-a'), _base);
    final row = (await container.read(managedPersonalServersProvider.future)).single;
    expect(row, (name: 'Home', tag: tag, host: 'service.example', protocol: 'vless', port: 443));
    await store.refreshRuntimeConnectionFileIfExists('profile-a', content: _base.replaceAll('ZEON', 'Updated'));
    expect(await tags(runtime), ['Updated', personalServerTag('Home'), tag]);
    final selection = ProxySelectionPersistence(prefs);
    await selection.stage(PendingProxySelection(groupTag: 'select', outboundTag: tag));
    await selection.clearRemovedPersonalSelection([]);
    expect(selection.readPending()?.outboundTag, tag);
    expect(await sync([]), isTrue);
    expect(selection.readPending(), isNull);
    expect(await tags(runtime), ['ZEON', personalServerTag('Home')]);
    expect((await store.readPersonal()).sources, [local.single.source]);
    expect(await container.read(managedPersonalServersProvider.future), isEmpty);
    expect(connection.restarts, 2);
  });

  test('other profiles, users or devices never inherit assignments', () async {
    await sync([_assignment]);
    expect(await tags(await store.createRuntimeConnectionFile('other', content: _base)), isNot(contains(tag)));
    for (final key in [
      MobileConnLinkImportService.prefUserId,
      MobileConnLinkImportService.prefManagedProfileId,
      StableDeviceIdService.prefDeviceId,
    ]) {
      final before = prefs.getString(key)!;
      await prefs.setString(key, '13');
      expect(await tags(await store.createRuntimeConnectionFile('profile-a')), isNot(contains(tag)));
      await expectLater(sync([]), throwsStateError);
      await prefs.setString(key, before);
    }
    expect(await tags(await store.createRuntimeConnectionFile('profile-a')), contains(tag));
  });

  test('malformed snapshots and stale support approvals cannot mutate the pool', () async {
    await sync([_assignment]);
    await expectLater(sync([_assignment, _assignment]), throwsFormatException);
    for (final invalid in ['https://other.example/sub', '${_assignment.config}\n$_local']) {
      await expectLater(sync([(id: _assignment.id, config: invalid)]), throwsFormatException);
    }
    await expectLater(service.delete(local, 0, canApply: () => false), throwsStateError);
    expect(await tags(runtime), ['ZEON', personalServerTag('Home'), tag]);
    expect((await store.readPersonal()).sources, [local.single.source]);
    expect(core.calls, 1);
  });
}

class _Profile extends ActiveProfile {
  @override
  Stream<ProfileEntity?> build() => Stream.value(
    ProfileEntity.remote(
      id: 'profile-a',
      active: true,
      name: 'QA',
      url: 'https://api.zeon-vps.online/open/fixture',
      lastUpdate: DateTime.now(),
    ),
  );
}

class _Connection extends ConnectionNotifier {
  int restarts = 0;
  @override
  Stream<ConnectionStatus> build() => Stream.value(const Connected());

  @override
  Future<void> restartForConfigChange(ProfileEntity? profile) async {
    restarts++;
  }
}

class _Core implements ZeonCoreService {
  int calls = 0;
  @override
  TaskEither<String, String> validateConfigContent(String content, bool debug) {
    calls++;
    final uri = Uri.parse(content);
    return TaskEither.right(
      jsonEncode({
        'outbounds': [
          {'type': uri.scheme, 'server': uri.host, 'server_port': uri.port, 'uuid': uri.userInfo},
        ],
      }),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Unexpected core call');
}
