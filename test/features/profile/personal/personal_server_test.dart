import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';

const _uuid = '00000000-0000-4000-8000-000000000001';
const _link = 'vless://$_uuid@edge.example:443';
const _singBox = {'type': 'vless', 'tag': 'Edge', 'server': 'edge.example', 'server_port': 443, 'uuid': _uuid};
const _xray = {
  'tag': 'proxy',
  'protocol': 'vless',
  'settings': {
    'vnext': [
      {
        'address': 'edge.example',
        'port': 443,
        'users': [
          {'id': _uuid, 'encryption': 'none'},
        ],
      },
    ],
  },
};

void main() {
  test('imports a sing-box Reality export without its temporary tag index', () {
    final node = {
      ..._singBox,
      'tag': 'Home § 0',
      'flow': 'xtls-rprx-vision',
      'packet_encoding': 'xudp',
      'tls': {
        'enabled': true,
        'server_name': 'front.example',
        'utls': {'enabled': true, 'fingerprint': 'chrome'},
        'reality': {
          'enabled': true,
          'public_key': base64UrlEncode(List.filled(32, 1)).replaceAll('=', ''),
          'short_id': 'abcd',
        },
      },
    };
    final server = PersonalServer.parse(
      jsonEncode({
        'outbounds': [node],
      }),
    ).single;
    expect(server.name, 'Home');
    final query = Uri.parse(server.coreInput).queryParameters;
    expect(query['security'], 'reality');
    expect(query['fp'], 'chrome');
    expect(query['flow'], 'xtls-rprx-vision');
    expect(query['packetencoding'], 'xudp');
    expect(query['sid'], 'abcd');
    expect(query['sni'], 'front.example');
    expect(() => PersonalServer.parse(jsonEncode({...node, 'tag': 'Home §hide§ § 0'})), throwsFormatException);
  });

  test('accepts a multiline paste and preserves encoded labels across edits and reloads', () {
    final servers = PersonalServer.parse('  $_link#%D0%A0%D0%A4%20%231\r\n\r\nvless://$_uuid@[2001:db8::1]:8443\n');
    expect(servers.map((s) => s.name), ['РФ #1', '2001:db8::1']);
    expect(servers.last.port, 8443);
    final renamed = servers.last.renamed('  🇳🇱 Дом #1 %20  ');
    expect(renamed.identity, servers.last.identity);
    expect(Uri.decodeComponent(Uri.parse(renamed.coreInput).fragment), '🇳🇱 Дом #1 %20');
    expect(PersonalServer.parse(renamed.source).single.coreInput, renamed.coreInput);
  });

  test('duplicate identity ignores names, case of host, defaults and order of parameters', () {
    final first = PersonalServer.parse('$_link?security=tls&type=ws&path=%2Fws#One').single;
    final second = PersonalServer.parse(
      'vless://$_uuid@EDGE.example:443?path=/ws&type=ws&encryption=none&security=tls#Two',
    ).single;
    expect(first.identity, second.identity);
    expect(first.identity, isNot(PersonalServer.parse('$_link?type=ws&security=tls&path=/other').single.identity));
    expect(PersonalServer.parse(jsonEncode(_xray)).single.identity, PersonalServer.parse(_link).single.identity);
    expect(PersonalServer.parse(jsonEncode(_singBox)).single.identity, PersonalServer.parse(_link).single.identity);
  });

  test('ray2sing query options keep case-sensitive values through editing and reloading', () {
    final pin = 'Ab' * 32;
    final server = PersonalServer.parse(
      '$_link?type=grpc&security=tls&serviceName=My%2FService&packetEncoding=xudp&allowInsecure=0'
      '&xrayHello=1%2C2%2C3&pinnedPeerCertSha256=$pin',
    ).single;
    final link = PersonalServer.parse(server.renamed('Дом').source).single.coreInput;
    expect(Uri.parse(link).queryParameters, {
      'type': 'grpc',
      'security': 'tls',
      'servicename': 'My/Service',
      'packetencoding': 'xudp',
      'allowinsecure': '0',
      'xrayhello': '1,2,3',
      'pinnedpeercertsha256': pin,
    });
    final http = PersonalServer.parse('$_link?type=tcp&headerType=http').single;
    expect(Uri.parse(http.coreInput).queryParameters['headertype'], 'http');
  });

  test('extracts only proxy leaves from Xray documents and discards listeners and routing', () {
    final key = base64UrlEncode(List.filled(32, 1)).replaceAll('=', '');
    final config = {
      'remarks': 'Сервер',
      'outbounds': [
        {
          ..._xray,
          'streamSettings': {
            'security': 'reality',
            'network': 'grpc',
            'realitySettings': {'serverName': 'front.example', 'publicKey': key, 'shortId': 'abcd'},
            'grpcSettings': {'serviceName': 'edge'},
          },
        },
        {'protocol': 'freedom', 'tag': 'direct'},
        {'protocol': 'blackhole', 'tag': 'block'},
      ],
      'inbounds': [
        {'listen': '127.0.0.1', 'port': 9070},
      ],
      'routing': {'domainStrategy': 'AsIs'},
      'dns': {
        'servers': ['https://dns.example/dns-query'],
      },
    };
    final servers = PersonalServer.parse(jsonEncode([config, _xray]));
    expect(servers, hasLength(2));
    expect(servers.first.name, 'Сервер');
    expect(servers.first.source, startsWith('vless://'));
    expect(servers.first.source, isNot(contains('dns.example')));
    expect(servers.first.source, isNot(contains('127.0.0.1')));
    final params = Uri.parse(servers.first.coreInput).queryParameters;
    expect(params['pbk'], key);
    expect(params['sid'], 'abcd');
    expect(params['type'], 'grpc');
    expect(params['servicename'], 'edge');
  });

  test('splits JSON peers into individually editable sources and keeps all credentials private', () {
    const document = {
      'protocol': 'trojan',
      'settings': {
        'servers': [
          {'address': 'a.example', 'port': 8443, 'password': 'test-a'},
          {'address': 'b.example', 'port': 443, 'password': 'test-b'},
        ],
      },
    };
    final servers = PersonalServer.parse(jsonEncode(document));
    expect(servers, hasLength(2));
    final edited = servers.first.renamed('Дом');
    expect(edited.identity, servers.first.identity);
    expect(edited.source, isNot(contains('test-b')));
    expect(PersonalServer.parse(edited.source).single.coreInput, edited.coreInput);
    expect(edited.coreInput, startsWith('trojan://'));
    expect(PersonalServer.parse(edited.coreInput).single.identity, edited.identity);
  });

  test('projects sing-box VLESS TLS and WebSocket settings onto a single link', () {
    final server = PersonalServer.parse(
      jsonEncode({
        ..._singBox,
        'tls': {'enabled': true, 'server_name': 'front.example'},
        'transport': {
          'type': 'ws',
          'path': '/ws',
          'headers': {'Host': 'edge.example'},
        },
      }),
    ).single;
    expect(Uri.parse(server.coreInput).queryParameters, {
      'type': 'ws',
      'security': 'tls',
      'sni': 'front.example',
      'path': '/ws',
      'host': 'edge.example',
    });
  });

  test('rejects subscriptions including mixed pastes, nested URLs and encoded payloads', () {
    const remote = 'https://provider.example/sub/private-test-string';
    for (final value in [
      remote,
      '$_link\n$remote',
      '$_link?url=$remote',
      '$_link?type=xhttp&extra=${Uri.encodeComponent(jsonEncode({'url': remote}))}',
      'hiddify://import/$remote',
      base64Encode(utf8.encode('$_link\n$_link')),
      jsonEncode([_xray, remote]),
      jsonEncode({
        'subscription': remote,
        'outbounds': [_xray],
      }),
      jsonEncode({
        'data': [_xray],
      }),
      jsonEncode({
        'outbounds': [
          {'type': 'direct'},
        ],
      }),
      jsonEncode({..._singBox, 'detour': 'proxy'}),
      jsonEncode({
        ..._singBox,
        'tls': {'enabled': true, 'certificate_path': '/tmp/cert'},
      }),
      jsonEncode({
        ..._xray,
        'proxySettings': {'tag': 'proxy-chain'},
      }),
      '{invalid-private-test-string',
    ]) {
      expect(
        () => PersonalServer.parse(value),
        throwsA(isA<FormatException>().having((e) => e.toString(), 'message', isNot(contains('private-test-string')))),
      );
    }
  });

  test('malformed or ambiguous input fails the entire paste', () {
    for (final value in [
      '',
      '[]',
      '{}',
      'vless://missing-id.example:443',
      'vless://bad@edge.example:443',
      'vless://$_uuid@host',
      'vless://$_uuid@host:0',
      'vless://$_uuid@host:65536',
      'vless://$_uuid@bad..example:443',
      '$_link/path',
      '$_link?security=reality',
      '$_link?security=tls&Security=none',
      '$_link?type=ws&path=%0D%0Akey',
      '$_link#%FE',
      '$_link\nvless://bad',
      jsonEncode([_xray, {}]),
      List.filled(101, _link).join('\n'),
      'a' * (256 * 1024 + 1),
    ]) {
      expect(() => PersonalServer.parse(value), throwsFormatException);
    }
  });

  test('rejects reserved tags, control characters and hidden selectors on import and rename', () {
    final server = PersonalServer.parse(_link).single;
    for (final name in ['SELECT', 'Автовыбор', 'авто | 1', 'balance', 'lowest', 'x§hide§', 'A\nB', 'a' * 65]) {
      expect(() => server.renamed(name), throwsFormatException);
      expect(() => PersonalServer.parse('$_link#${Uri.encodeComponent(name)}'), throwsFormatException);
    }
  });
}
