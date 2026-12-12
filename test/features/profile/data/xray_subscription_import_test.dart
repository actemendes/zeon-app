import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/profile/data/profile_parser.dart';

void main() {
  Map<String, dynamic> proxy(String tag) => {
    'tag': tag,
    'protocol': 'vless',
    'settings': {
      'vnext': [
        {
          'address': 'node.example',
          'port': 443,
          'users': [
            {'id': '00000000-0000-4000-8000-000000000001', 'encryption': 'none'},
          ],
        },
      ],
    },
    'streamSettings': {
      'network': 'xhttp',
      'security': 'reality',
      'realitySettings': {
        'serverName': 'front.example',
        'fingerprint': 'firefox',
        'shortId': '12',
        'password': 'fixture',
      },
      'xhttpSettings': {
        'path': '/edge?a=b',
        'mode': 'packet-up',
        'extra': {'noSSEHeader': true},
      },
    },
  };
  final named = {
    'remarks': 'Server A',
    'outbounds': [
      proxy('proxy'),
      {'protocol': 'freedom', 'tag': 'direct'},
    ],
  };
  final balanced = {
    'remarks': 'Auto',
    'routing': {
      'balancers': [
        {'tag': 'pool'},
      ],
    },
    'outbounds': [
      proxy('edge-1'),
      {'protocol': 'blackhole', 'tag': 'block'},
    ],
  };

  test('a formatted Xray array keeps the named version of an automatic candidate exactly once', () {
    final raw = const JsonEncoder.withIndent('  ').convert([balanced, named]);
    for (final body in [raw, base64Encode(utf8.encode(raw)), '${jsonEncode(balanced)}\n${jsonEncode(named)}']) {
      final result = ProfileParser.normalizeContentForCoreImport(body);
      expect(result.split('\n'), hasLength(1));
      final uri = Uri.parse(result);
      expect(uri.scheme, 'vless');
      expect(Uri.decodeComponent(uri.fragment), 'Server A');
      expect(uri.queryParameters, containsPair('sni', 'front.example'));
      expect(uri.queryParameters, containsPair('fp', 'firefox'));
      expect(uri.queryParameters, containsPair('pbk', 'fixture'));
      expect(uri.queryParameters, containsPair('sid', '12'));
      expect(uri.queryParameters, containsPair('mode', 'packet-up'));
      expect(uri.queryParameters, containsPair('path', '/edge?a=b'));
      expect(jsonDecode(uri.queryParameters['extra']!), {'noSSEHeader': true});
    }
  });

  test('standalone balancer keeps its selectable leaves and rejects infrastructure', () {
    final result = ProfileParser.normalizeContentForCoreImport(jsonEncode(balanced));
    expect(Uri.parse(result).fragment, 'edge-1');
  });

  test('nested subscriptions preserve multiple users, flat Trojan and malformed siblings', () {
    final second = proxy('other');
    second['settings'] = {
      'vnext': [
        {'address': 'bad.example', 'port': 99999},
        {
          'address': 'node.example',
          'port': 443,
          'users': [
            {'id': 'first'},
            {'id': 'second'},
          ],
        },
      ],
    };
    final data = {
      'data': {
        'configs': [
          {
            'outbounds': [second],
          },
          {
            'protocol': 'trojan',
            'settings': {'address': 'v6.example', 'password': 'a:b@c', 'port': 8443},
            'streamSettings': {
              'network': 'grpc',
              'grpcSettings': {'serviceName': 'fixture'},
            },
          },
        ],
      },
    };
    final result = ProfileParser.normalizeContentForCoreImport(jsonEncode(data)).split('\n').map(Uri.parse).toList();
    expect(result.map((u) => Uri.decodeComponent(u.userInfo)), ['first', 'second', 'a:b@c']);
    expect(result.last.queryParameters['serviceName'], 'fixture');
  });

  test('sing-box configuration stays native', () {
    final body = {
      'outbounds': [
        {'type': 'direct', 'tag': 'direct'},
      ],
      'dns': {'servers': []},
    };
    expect(jsonDecode(ProfileParser.normalizeContentForCoreImport(jsonEncode(body))), body);
  });
}
