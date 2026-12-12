import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';

const _uuid = '00000000-0000-4000-8000-000000000001';
const _base = 'vless://$_uuid@edge.example:443';
const _vmess = {
  'v': '2',
  'add': 'edge.example',
  'port': '443',
  'id': _uuid,
  'aid': '0',
  'net': 'ws',
  'type': 'none',
  'host': 'cdn.example',
  'path': '/path',
  'tls': 'tls',
  'sni': 'tls.example',
  'allowInsecure': false,
  'ps': 'Home',
};
const _node = {'type': 'vless', 'server': 'edge.example', 'server_port': 443, 'uuid': _uuid};
String _encode(String data) => base64UrlEncode(utf8.encode(data)).replaceAll('=', '');
String _extra(Map<String, dynamic> data) => Uri.encodeComponent(jsonEncode(data));
PersonalServer _parse(String value) => PersonalServer.parse(value).single;

void main() {
  test('SIP002, older SS and Xray share one identity without losing symbols', () {
    const auth = 'aes-128-gcm:test:a@b#c+г%25';
    final links = [
      'ss://${_encode(auth)}@EDGE.example:8443/#First',
      'ss://${_encode('$auth@edge.example:8443')}#Second',
      'ss://aes-128-gcm:${Uri.encodeComponent(auth.substring('aes-128-gcm:'.length))}@edge.example:8443',
      jsonEncode({
        'protocol': 'shadowsocks',
        'settings': {
          'servers': [
            {
              'method': 'aes-128-gcm',
              'password': auth.substring('aes-128-gcm:'.length),
              'address': 'edge.example',
              'port': 8443,
            },
          ],
        },
      }),
    ];
    final servers = links.map(_parse).toList();
    expect(servers.map((s) => s.identity).toSet(), hasLength(1));
    expect(Uri.decodeComponent(Uri.parse(servers.first.coreInput).userInfo), auth);
    expect(servers.first.name, 'First');
    expect(servers.last.protocol, 'shadowsocks');
    expect(_parse(servers.first.renamed('Дом').source).identity, servers.first.identity);
  });

  test('Trojan defaults to TLS and escapes credentials as a single password', () {
    const pass = 'a:b@c%23';
    final link = _parse('trojan://${Uri.encodeComponent(pass)}@edge.example:443?type=ws&path=%2Fws');
    final uri = Uri.parse(link.coreInput);
    expect(Uri.decodeComponent(uri.userInfo), pass);
    expect(uri.userInfo, isNot(contains(':')));
    expect(uri.queryParameters['security'], 'tls');
    expect(_parse(link.renamed('Test').source).identity, link.identity);
  });

  test('direct aliases, Base64 VMess and multiline input can be renamed and reloaded', () {
    final vmess = 'vmess://${_encode(jsonEncode(_vmess))}';
    const hy = 'hy2://test@edge.example:443?sni=cdn.example&obfs=salamander&obfs-password=mask#Demo';
    final servers = PersonalServer.parse('$vmess\n$hy\n$_base');
    expect(servers.map((s) => s.protocol), ['vmess', 'hysteria2', 'vless']);
    final decoded = jsonDecode(utf8.decode(base64Decode(servers.first.coreInput.substring(8)))) as Map<String, dynamic>;
    expect(decoded['allowinsecure'], '0');
    expect(decoded['net'], 'ws');
    expect(decoded['tls'], 'tls');
    expect(decoded['path'], '/path');
    expect(_parse(hy.replaceFirst('hy2', 'hysteria2')).identity, servers[1].identity);
    for (final server in servers) {
      final renamed = server.renamed('Дом %20 #1');
      final reloaded = _parse(renamed.source);
      expect(reloaded.name, 'Дом %20 #1');
      expect(reloaded.identity, server.identity);
      expect(reloaded.coreInput, renamed.coreInput);
    }
  });

  test('sing-box headers and separate XHTTP download fields survive URI projection', () {
    final ws = _parse(
      jsonEncode({
        ..._node,
        'transport': {
          'type': 'ws',
          'path': '/app',
          'headers': {
            'Host': 'cdn.example',
            'X-Check': ['ok'],
          },
        },
      }),
    );
    final wsParams = Uri.parse(ws.coreInput).queryParameters;
    expect(wsParams['host'], 'cdn.example');
    expect(jsonDecode(wsParams['headers']!), {'X-Check': 'ok'});
    final xhttp = _parse(
      jsonEncode({
        ..._node,
        'transport': {
          'type': 'xhttp',
          'mode': 'packet-up',
          'host': 'cdn.example',
          'path': '/upload',
          'headers': {'X-Check': 'ok'},
          'downloadSettings': {
            'server': 'dl.example',
            'server_port': 8443,
            'path': '/download',
            'host': 'other.example',
            'tls': {'enabled': true, 'server_name': 'down.example'},
          },
        },
      }),
    );
    final params = Uri.parse(xhttp.coreInput).queryParameters;
    expect(params['mode'], 'packet-up');
    expect(params['path'], '/upload');
    expect(jsonDecode(params['extra']!), {
      'headers': {'X-Check': 'ok'},
      'downloadSettings': {
        'address': 'dl.example',
        'port': 8443,
        'path': '/download',
        'host': 'other.example',
        'security': 'tls',
        'tlsSettings': {'serverName': 'down.example'},
      },
    });
    expect(_parse(xhttp.source).identity, xhttp.identity);
  });

  test('explicitly disabled ECH never activates ECH in the native parser', () {
    for (final off in ['false', '0']) {
      final vless = _parse('$_base?security=tls&ech=$off');
      expect(Uri.parse(vless.coreInput).queryParameters, isNot(contains('ech')));
      final vm = _parse('vmess://${_encode(jsonEncode({..._vmess, 'ech': off}))}');
      final payload = jsonDecode(utf8.decode(base64Decode(vm.coreInput.substring(8))));
      expect(payload, isNot(contains('ech')));
    }
  });

  test('reject unsupported or ambiguous options without exposing pasted credentials', () {
    const remote = 'https://operator.example/private-test-string';
    for (final input in [
      'ss://${_encode('aes-128-gcm:password')}@edge.example:443?plugin=unhandled',
      'ss://${_encode(remote)}',
      'ss://${_encode('aes-128-gcm:')}@edge.example:8443',
      'vmess://${_encode(remote)}',
      'vmess://${_encode(jsonEncode({..._vmess, 'url': remote}))}',
      'vmess://${_encode(jsonEncode({..._vmess, 'net': 'unsupported'}))}',
      'trojan://password@edge.example:443?detour=x',
      'trojan://password@edge.example:443?ech=invalid!',
      '$_base?security=tls&spx=%2Funsupported',
      'hy2://secret@edge.example:443?obfs=salamander',
      'hy2://secret@edge.example:443?obfs-password=mask',
      'hy2://secret@edge.example:443?insecure=0&insecure=1',
      'hy2://secret@edge.example:443\n$remote',
      '$_base?type=ws&headers=${_extra({'Host': 'other.example'})}',
      '$_base?type=ws&headers=${_extra({'X-Test': 'a\rb'})}',
      '$_base?type=xhttp&extra=${_extra({
        'downloadSettings': {'security': 'tls'},
      })}',
      '$_base?type=xhttp&extra=${_extra({
        'downloadSettings': {
          'security': 'tls',
          'tlsSettings': {'pinnedPeerCertSha256': 'AB' * 32},
        },
      })}',
    ]) {
      expect(
        () => PersonalServer.parse(input),
        throwsA(isA<FormatException>().having((e) => e.toString(), 'message', isNot(contains('private-test-string')))),
      );
    }
  });
}
