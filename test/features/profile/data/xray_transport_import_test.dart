import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/profile/data/profile_parser.dart';

void main() {
  String convert(Map<String, dynamic> stream, {bool strict = true}) => ProfileParser.normalizeContentForCoreImport(
    jsonEncode({
      'protocol': 'vless',
      'settings': {'address': 'node.example', 'port': 443, 'id': '00000000-0000-4000-8000-000000000001'},
      'streamSettings': stream,
    }),
    strictTransport: strict,
  );

  test('upgrade transports retain additional headers and split off Host', () {
    for (final network in ['ws', 'httpupgrade']) {
      final stream = {
        'network': network,
        '${network}Settings': {
          'path': '/chat?token=hello',
          'headers': {'hOsT': 'edge.example', 'X-Check': 'Keep+A&B'},
        },
      };
      for (final strict in [true, false]) {
        final params = Uri.parse(convert(stream, strict: strict)).queryParameters;
        expect(params['path'], '/chat?token=hello');
        expect(params['host'], 'edge.example');
        expect(jsonDecode(params['headers']!), {'X-Check': 'Keep+A&B'});
      }
    }
  });

  test('XHTTP preserves independent stream settings and nested download headers', () {
    for (final network in ['xhttp', 'splithttp']) {
      final download = {
        'address': 'download.example',
        'port': 8443,
        'security': 'tls',
        'network': network,
        'tlsSettings': {'serverName': 'front.example'},
        '${network}Settings': {
          'host': 'origin.example',
          'path': '/download',
          'extra': {
            'headers': {'X-Check': 'Keep'},
            'noSSEHeader': true,
          },
        },
      };
      final uri = Uri.parse(
        convert({
          'network': network,
          'security': 'tls',
          '${network}Settings': {
            'host': 'up.example',
            'path': '/upload',
            'mode': 'packet-up',
            'extra': {'downloadSettings': download},
          },
        }),
      );
      expect(uri.queryParameters['path'], '/upload');
      expect(jsonDecode(uri.queryParameters['extra']!), {'downloadSettings': download});
    }
  });

  test('unrepresentable manual transports do not fall back to a different transport', () {
    for (final stream in [
      {
        'network': 'tcp',
        'tcpSettings': {
          'header': {'type': 'http'},
        },
      },
      {
        'network': 'grpc',
        'grpcSettings': {'multiMode': true},
      },
      {
        'network': 'ws',
        'wsSettings': {
          'headers': {'Foo': 'one\r\ntwo'},
        },
      },
      {
        'network': 'ws',
        'wsSettings': {
          'host': 'one.example',
          'headers': {'Host': 'two.example'},
        },
      },
      {
        'network': 'xhttp',
        'security': 'tls',
        'finalmask': {
          'tcp': [
            {
              'type': 'fragment',
              'settings': {'length': 16, 'packets': 'tlshello'},
            },
          ],
        },
      },
      {
        'network': 'xhttp',
        'xhttpSettings': {
          'downloadSettings': {'security': 'tls'},
        },
      },
      {
        'network': 'xhttp',
        'xhttpSettings': {'unknownOption': 'required'},
      },
    ]) {
      expect(convert(stream), isEmpty);
    }
  });
}
