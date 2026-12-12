import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';

void main() {
  const first = 'vless://00000000-0000-4000-8000-000000000001@one.example:443';
  const second = 'vless://00000000-0000-4000-8000-000000000002@two.example:8443';

  test('a second import appends only distinct endpoints and resolves name conflicts', () {
    final original = PersonalServer.parse('$first#Home');
    final saved = mergePersonalServers(original, PersonalServer.parse('$first#Duplicate\n$second#Home'));
    expect(saved.map((s) => s.name), ['Home', 'Home (2)']);
    expect(original.length, 1);
    expect(() => mergePersonalServers(saved, PersonalServer.parse(first)), throwsFormatException);
    expect(() => mergePersonalServers(saved, PersonalServer.parse(first), replaceIndex: 1), throwsFormatException);
    final renamed = mergePersonalServers(saved, [saved[1].renamed('Office')], replaceIndex: 1);
    expect(renamed[1].identity, saved[1].identity);
    expect(renamed[1].name, 'Office');
  });

  test('only runtime outbounds change, including on subscription refresh and removal', () {
    final tag = personalServerTag('Home');
    final personal = [
      {'type': 'vless', 'tag': tag, 'server': 'one.example', 'server_port': 443},
    ];
    for (final name in ['ZEON', 'Updated ZEON', tag]) {
      final managed = {'type': 'vless', 'tag': name, 'server': 'managed.example', 'server_port': 443};
      final config = {
        'outbounds': [managed],
        'endpoints': [
          {'tag': 'Tunnel'},
        ],
        'route': {'final': 'select'},
      };
      final original = jsonEncode(config);
      final merged = jsonDecode(withPersonalServers(original, personal)) as Map;
      final pool = merged['outbounds'] as List;
      expect(pool, hasLength(2));
      expect(pool.first, managed);
      expect((pool.last as Map)['tag'], isNot(name));
      expect(merged['route'], config['route']);
      expect(merged['endpoints'], config['endpoints']);
      expect(personal.single['tag'], tag);
      expect(withPersonalServers(original, []), original);
    }
  });
}
