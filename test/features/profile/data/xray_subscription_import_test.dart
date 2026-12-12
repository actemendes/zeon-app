import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/profile/data/profile_parser.dart';

void main() {
  test('preserves Hysteria2 authentication and its single UDP layer', () {
    const layer = {
      'type': 'salamander',
      'settings': {'password': 'test&value=+%'},
    };
    Map<String, dynamic> profile(List<Object> layers) => {
      'protocol': 'hysteria',
      'settings': {'address': 'node.example', 'port': 443, 'version': 2},
      'streamSettings': {
        'network': 'hysteria',
        'security': 'tls',
        'tlsSettings': {'serverName': 'server.example'},
        'hysteriaSettings': {'auth': 'test:a@b/%?'},
        'finalmask': {'udp': layers},
      },
    };
    final input = jsonEncode([
      profile([layer]),
      profile([layer, layer]),
      profile([
        {'type': 'unsupported'},
      ]),
      profile([
        {'type': 'salamander'},
      ]),
    ]);
    final uri = Uri.parse(ProfileParser.normalizeContentForCoreImport(input).split('\n').single);
    expect(Uri.decodeComponent(uri.userInfo), 'test:a@b/%?');
    expect(uri.queryParameters['obfs'], 'salamander');
    expect(uri.queryParameters['obfs-password'], 'test&value=+%');
  });

  test('imports plain Shadowsocks peers and preserves password delimiters', () {
    const peer = {'address': 'edge.example', 'port': 443, 'method': 'chacha20-ietf-poly1305', 'password': 'demo:@/%?#'};
    final outbound = {
      'protocol': 'shadowsocks',
      'settings': {
        'servers': [
          peer,
          {...peer, 'plugin': 'unsupported'},
        ],
      },
    };
    final content = ProfileParser.normalizeContentForCoreImport(
      jsonEncode([
        outbound,
        {
          ...outbound,
          'streamSettings': {'security': 'tls'},
        },
        {
          ...outbound,
          'streamSettings': {'network': 'ws'},
        },
      ]),
    );
    final uri = Uri.parse(content.split('\n').single);
    expect(uri.scheme, 'ss');
    expect(uri.host, 'edge.example');
    expect(Uri.decodeComponent(uri.userInfo), 'chacha20-ietf-poly1305:demo:@/%?#');
  });

  final fixtureKey = base64UrlEncode(List.generate(32, (i) => i + 1)).replaceAll('=', '');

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
        'password': fixtureKey,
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
      expect(uri.queryParameters, containsPair('pbk', fixtureKey));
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
          'address': '[broken:host',
          'port': 443,
          'users': [
            {'id': 'discard'},
          ],
        },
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
              'grpcSettings': {'serviceName': 'fixture', 'authority': 'edge.example:8443'},
            },
          },
        ],
      },
    };
    final result = ProfileParser.normalizeContentForCoreImport(jsonEncode(data)).split('\n').map(Uri.parse).toList();
    expect(result.map((u) => Uri.decodeComponent(u.userInfo)), ['first', 'second', 'a:b@c']);
    expect(result.last.queryParameters['serviceName'], 'fixture');
    expect(result.last.queryParameters['authority'], 'edge.example:8443');
  });

  test('provider ClientHello settings are scoped to supported VLESS TLS streams', () {
    Uri imported(String network, Map<String, Object> settings, {bool chained = false}) {
      final layer = {'type': 'fragment', 'settings': settings};
      final outbound = proxy('proxy')
        ..['streamSettings'] = {
          'network': network,
          'security': 'tls',
          'tlsSettings': {'serverName': 'edge.example'},
          'finalmask': {
            'tcp': [layer, if (chained) layer],
          },
        };
      return Uri.parse(ProfileParser.normalizeContentForCoreImport(jsonEncode([
        {
          'remarks': 'Fixture',
          'outbounds': [outbound],
        },
      ])));
    }

    final hello = {'packets': 'tlshello', 'length': '10-20', 'delay': '0'};
    expect(imported('grpc', hello).queryParameters['xrayHello'], '10-20,0');
    expect(imported('ws', {...hello, 'maxSplit': 3}).queryParameters['xrayHello'], '10-20,0,3');
    expect(imported('tcp', hello).queryParameters['xrayHello'], isNull);
    expect(imported('grpc', hello, chained: true).queryParameters['xrayHello'], isNull);
    expect(imported('grpc', {...hello, 'length': '0'}).queryParameters['xrayHello'], isNull);
    expect(imported('ws', {...hello, 'delay': '99999'}).queryParameters['xrayHello'], isNull);
  });

  test('whole-certificate pins survive Xray TLS import without an insecure fallback', () {
    final compact = List.filled(32, 'af').join();
    final separated = List.filled(32, 'A0').join(':');
    Map<String, dynamic> stream(Object? pin) => {
      'security': 'tls',
      'tlsSettings': {'allowInsecure': true, 'pinnedPeerCertSha256': pin},
    };
    final result = ProfileParser.normalizeContentForCoreImport(
      jsonEncode([
        {...proxy('first'), 'streamSettings': stream(compact)},
        {
          'protocol': 'hysteria',
          'settings': {'address': 'node.example', 'port': 443, 'version': 2},
          'streamSettings': {
            ...stream(separated),
            'hysteriaSettings': {'auth': 'demo'},
          },
        },
        for (final pin in [
          null,
          '',
          'AA',
          '$compact:',
          separated.replaceFirst(':', '-'),
          [compact],
        ])
          {...proxy('invalid'), 'streamSettings': stream(pin)},
        {...proxy('other'), 'protocol': 'vmess', 'streamSettings': stream(compact)},
        {
          ...proxy('plaintext'),
          'streamSettings': {...stream(compact), 'security': 'none'},
        },
      ]),
    );
    final links = result.split('\n').map(Uri.parse).toList();
    expect(links.map((link) => link.scheme), ['vless', 'hy2']);
    expect(links.first.queryParameters['pinnedPeerCertSha256'], compact);
    expect(links.last.queryParameters['pinSHA256'], separated);
    expect(links.first.queryParameters.containsKey('allowInsecure'), isFalse);
    expect(links.last.queryParameters.containsKey('insecure'), isFalse);
  });

  test('malformed or unsupported Xray trust settings cannot affect a valid sibling', () {
    final rejected = <Map<String, dynamic>>[
      {'security': 'xtls'},
      for (final key in [
        'pinnedPeerCertSha256',
        'pinnedPeerCertificateChainSha256',
        'pinnedPeerCertificatePublicKeySha256',
        'certificates',
        'verifyPeerCertInNames',
      ])
        {
          'security': 'tls',
          'tlsSettings': {
            'allowInsecure': true,
            key: ['test'],
          },
        },
      for (final settings in [
        {'publicKey': 'bad'},
        {'publicKey': fixtureKey, 'shortId': '123'},
        {'publicKey': fixtureKey, 'shortId': 'xy'},
        {'publicKey': fixtureKey, 'shortId': '0123456789abcdef01'},
        {'publicKey': fixtureKey, 'mldsa65Verify': 'required'},
      ])
        {'security': 'reality', 'realitySettings': settings},
      {
        'network': 'xhttp',
        'security': 'tls',
        'xhttpSettings': {
          'extra': {
            'downloadSettings': {
              'security': 'tls',
              'tlsSettings': {'pinnedPeerCertSha256': 'test'},
            },
          },
        },
      },
    ];
    final body = jsonEncode([
      for (final stream in rejected) {...proxy('unsafe'), 'streamSettings': stream},
      proxy('good'),
    ]);
    final links = ProfileParser.normalizeContentForCoreImport(body).split('\n');
    expect(Uri.parse(links.single).fragment, 'good');
  });

  test('a malformed display name cannot discard adjacent URI entries', () {
    const links = [
      'vless://first@node.example:443#First',
      'vless://bad@node.example:443#%FF',
      'vless://second@node.example:443#Second',
    ];
    for (final body in [jsonEncode(links), links.join('\n')]) {
      expect(ProfileParser.normalizeContentForCoreImport(body).split('\n'), [links.first, links.last]);
    }
    expect(ProfileParser.protocol(links.join('\n')), 'First');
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
