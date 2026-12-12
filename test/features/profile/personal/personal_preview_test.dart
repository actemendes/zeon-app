import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart' show TaskEither;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/features/profile/data/profile_config_store.dart';
import 'package:zeon/features/profile/data/profile_data_providers.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/zeoncore/zeon_core_service.dart';
import 'package:zeon/zeoncore/zeon_core_service_provider.dart';

const _uuid = '00000000-0000-4000-8000-000000000001';
const _home = 'vless://$_uuid@home.example:443#Home';
const _office = 'vless://$_uuid@office.example:8443?type=grpc&security=tls#Office';

void main() {
  late _PreviewCore core;
  late _PreviewStore store;
  late PersonalServersService service;
  late List<PersonalServer> current;

  setUp(() {
    current = PersonalServer.parse(_home);
    core = _PreviewCore();
    store = _PreviewStore();
    final container = ProviderContainer(
      overrides: [zeonCoreServiceProvider.overrideWithValue(core), profileConfigStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    service = container.read(personalServiceProvider);
  });

  tearDown(() => expect(store.writes, 0, reason: 'Previewing must not commit anything.'));

  test('only new rows are previewed and renaming does not change the validated parameters', () async {
    final draft = await service.prepare(current, '$_home\n$_office\n$_office');
    expect(draft.count, 1);
    expect(draft.skipped, 2);
    expect(draft.server(0).host, 'office.example');
    expect(draft.protocol(0), 'VLESS · GRPC · TLS');
    expect(() => draft.parameters(1), throwsRangeError);
    expect(() => draft.renamed(0, 'Home'), throwsFormatException);
    final renamed = draft.renamed(0, 'Work');
    expect(renamed.server(0).name, 'Work');
    expect(renamed.server(0).identity, draft.server(0).identity);
    expect(draft.server(0).name, 'Office');
    expect(jsonDecode(renamed.parameters(0)), {
      'type': 'vless',
      'tag': 'Work',
      'server': 'office.example',
      'server_port': 8443,
      'uuid': _uuid,
      'transport': {'type': 'grpc'},
      'tls': {'enabled': true},
    });
    expect(current.single.name, 'Home');
    expect(core.calls, 1);
  });

  test('details and rename use the saved personal outbound without revalidating', () async {
    store.saved = (
      sources: [current.single.source],
      outbounds: [
        {
          'type': 'vless',
          'tag': personalServerTag('Home'),
          'server': 'home.example',
          'server_port': 443,
          'tls': {
            'enabled': true,
            'reality': {'enabled': true},
          },
        },
      ],
    );
    final draft = await service.inspect(current, 0);
    expect(draft.count, 1);
    expect(draft.protocol(0), 'VLESS · Reality');
    final updated = draft.renamed(0, 'House');
    expect(jsonDecode(updated.parameters(0)), {...store.saved.outbounds.single, 'tag': 'House'});
    expect(store.saved.outbounds.single['tag'], personalServerTag('Home'));
    expect(core.calls, 0);
  });

  test('subscription URLs and duplicate-only pastes never reach the core', () async {
    for (final input in ['https://operator.example/sub', '$_office\nhttps://operator.example/sub', _home]) {
      await expectLater(service.prepare(current, input), throwsFormatException);
    }
    expect(core.calls, 0);
  });
}

class _PreviewCore implements ZeonCoreService {
  int calls = 0;

  @override
  TaskEither<String, String> validateConfigContent(String content, bool debug) {
    calls++;
    final links = content.split('\n').map(Uri.parse);
    return TaskEither.right(
      jsonEncode({
        'outbounds': [
          for (final uri in links)
            {
              'type': uri.scheme,
              'tag': uri.fragment,
              'server': uri.host,
              'server_port': uri.port,
              'uuid': uri.userInfo,
              if (uri.queryParameters['type'] case final type?) 'transport': {'type': type},
              if (uri.queryParameters['security'] == 'tls') 'tls': {'enabled': true},
            },
        ],
      }),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Unexpected core call');
}

class _PreviewStore implements ProfileConfigStore {
  late PersonalBundle saved;
  int writes = 0;

  @override
  Future<PersonalBundle> readPersonal() async => saved;

  @override
  Future<void> writePersonal(PersonalBundle bundle) async {
    writes++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Unexpected storage call');
}
