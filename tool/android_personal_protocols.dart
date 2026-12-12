import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:zeon/features/profile/personal/personal_outbound_guard.dart';
import 'package:zeon/features/profile/personal/personal_probe.dart';
import 'package:zeon/features/profile/personal/personal_server.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';

import 'android_personal_ws_probe.dart';

const _uuid = '00000000-0000-4000-8000-000000000001';
const _ws =
    '{"protocol":"vless","tag":"QA-WS","settings":{"vnext":[{"address":"ws.example","port":443,"users":[{"id":"00000000-0000-4000-8000-000000000001"}]}]},"streamSettings":{"network":"ws","security":"tls","tlsSettings":{"serverName":"front.example"},"wsSettings":{"headers":{"Host":"cdn.example","X-Check":"Required"},"path":"/app"}}}';
const _xhttp =
    '{"protocol":"vless","tag":"QA-X","settings":{"vnext":[{"address":"xh.example","port":443,"users":[{"id":"00000000-0000-4000-8000-000000000001"}]}]},"streamSettings":{"network":"xhttp","security":"tls","tlsSettings":{"serverName":"front.example"},"xhttpSettings":{"host":"cdn.example","path":"/stream","mode":"packet-up","extra":{"headers":{"X-Check":"ok"},"scMaxEachPostBytes":64000,"downloadSettings":{"address":"download.example","port":8443,"security":"tls","tlsSettings":{"serverName":"down.example"},"network":"xhttp","xhttpSettings":{"host":"down.example","path":"/download"}}}}}}';
const _ss =
    '{"protocol":"shadowsocks","tag":"QA-SS","settings":{"servers":[{"address":"ss.example","port":12345,"method":"aes-128-gcm","password":"QaOnly@A:B"}]}}';

typedef _Json = Map<String, dynamic>;

void _check(bool ok) {
  if (!ok) throw StateError('Unexpected personal server conversion');
}

Future<void> runPersonalProtocolChecks(PersonalServersService service, _Json result) async {
  final cases = <String, Object>{};
  result['protocols'] = cases;
  final encoded = base64Url.encode(utf8.encode('aes-128-gcm:QaOnly@A:B')).replaceAll('=', '');
  final vm = base64Encode(
    utf8.encode(
      jsonEncode({
        'v': '2',
        'ps': 'VM',
        'add': 'vm.example',
        'port': '443',
        'id': _uuid,
        'aid': 0,
        'scy': 'auto',
        'net': 'ws',
        'tls': 'tls',
        'allowInsecure': true,
        'host': 'cdn.example',
        'path': '/app',
        'sni': 'front.example',
      }),
    ),
  );
  final samples = {
    'xhttp': _xhttp,
    'ech_off': 'vless://$_uuid@tls.example:443?security=tls&ech=0&alpn=h2,http%2F1.1#TLS',
    'ss_legacy': 'ss://${base64Encode(utf8.encode('aes-128-gcm:QaOnly@A:B@ss.example:12345'))}#Old',
    'ws': _ws,
    'ss_json': _ss,
    'trojan_json': jsonEncode({
      'protocol': 'trojan',
      'settings': {'address': 'tr.example', 'port': 443, 'password': ' with spaces '},
      'streamSettings': {'network': 'tcp', 'security': 'tls'},
    }),
    'ss': 'ss://$encoded@ss.example:12345#Office',
    'vmess': 'vmess://$vm',
    'trojan': 'trojan://QaOnly%40A%3AB@tr.example:443?security=tls&sni=front.example#TR',
    'hy2': 'hy2://QaOnly%40A%3AB@hy.example:443?sni=front.example&obfs=salamander&obfs-password=QaSalt#HY',
    'hysteria2': 'hysteria2://QaOnly%40A%3AB@hy.example:443?sni=front.example#HY',
    'split':
        'vless://$_uuid@xh.example:443?type=splithttp&security=tls&sni=front.example&host=cdn.example&path=%2Fstream&mode=packet-up#QA',
    'grpc':
        'vless://$_uuid@g.example:8443?type=grpc&serviceName=TestCase&authority=app.example&security=tls&sni=front.example#GRPC',
    'reality':
        'vless://$_uuid@home.example:443?security=reality&flow=xtls-rprx-vision&sni=front.example&fp=chrome&pbk=AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE&sid=abcd#Home',
  };
  for (final entry in samples.entries) {
    result['phase'] = 'import_${entry.key}';
    var step = 'parse';
    try {
      final expected = PersonalServer.parse(entry.value).single;
      step = 'prepare';
      final draft = await service.prepare(const [], entry.value);
      step = 'rename';
      final saved = draft.renamed(0, 'Test').server(0);
      final reloaded = PersonalServer.parse(saved.source).single;
      _check(reloaded.identity == expected.identity && reloaded.name == 'Test');
      final node = jsonDecode(draft.parameters(0)) as _Json;
      final transport = (node['transport'] as _Json?) ?? {};
      final tls = (node['tls'] as _Json?) ?? {};
      step = 'fields';
      switch (entry.key) {
        case 'xhttp':
          final dl = transport['downloadSettings'] as _Json;
          _check(
            transport['mode'] == 'packet-up' &&
                transport['path'] == '/stream' &&
                dl['path'] == '/download' &&
                dl['host'] == 'down.example' &&
                (dl['tls'] as _Json)['server_name'] == 'down.example' &&
                (transport['headers'] as _Json)['X-Check'] == 'ok',
          );
        case 'ws':
          final headers = transport['headers'] as _Json;
          _check(headers['Host'] == 'cdn.example' && headers['X-Check'] == 'Required');
          final lost = {
            ...node,
            'transport': {
              ...transport,
              'headers': {'Host': 'cdn.example'},
            },
          };
          var rejected = false;
          try {
            verifyPersonalOutbound(expected, lost);
          } on FormatException {
            rejected = true;
          }
          _check(rejected);
        case 'ech_off':
          _check(
            tls['enabled'] == true &&
                tls['ech'] == null &&
                listEquals((tls['alpn'] as List).cast<String>(), ['h2', 'http/1.1']),
          );
        case 'ss_legacy':
        case 'ss':
        case 'ss_json':
          _check(node['method'] == 'aes-128-gcm' && node['password'] == 'QaOnly@A:B');
        case 'vmess':
          _check(tls['insecure'] == true && transport['type'] == 'ws');
        case 'hy2':
          _check((node['obfs'] as _Json)['password'] == 'QaSalt' && node['password'] == 'QaOnly@A:B');
        case 'trojan':
        case 'hysteria2':
          _check(node['password'] == 'QaOnly@A:B' && tls['enabled'] == true);
        case 'trojan_json':
          _check(node['password'] == ' with spaces ' && tls['enabled'] == true);
        case 'split':
          _check(transport['type'] == 'xhttp' && transport['path'] == '/stream');
        case 'grpc':
          _check(transport['service_name'] == 'TestCase' && transport['authority'] == 'app.example');
        case 'reality':
          _check((tls['reality'] as _Json)['short_id'] == 'abcd');
      }
      cases[entry.key] = 'pass';
    } catch (error) {
      cases[entry.key] = '$step/${error.runtimeType}';
    }
  }
  result['phase'] = 'rejections';
  for (final s in [
    'https://other.example/sub',
    'vless://$_uuid@tls.example:443?security=tls&type=ws&alpn=h2',
    '${samples['reality']!.split('#').first}&spx=%2Funsupported',
    '${samples['ss']}\nhttps://other.example/sub',
    _xhttp.replaceFirst('"tlsSettings":{"serverName":"down.example"},', ''),
    _ss.replaceFirst('"method"', '"plugin":"unknown","method"'),
  ]) {
    var denied = false;
    try {
      await service.prepare(const [], s);
    } on FormatException {
      denied = true;
    }
    _check(denied);
  }
  result['phase'] = 'multi_protocol';
  final batch = await service.prepare(
    const [],
    ['ss', 'trojan', 'vmess', 'hy2', 'split'].map((name) => samples[name]!).join('\n'),
  );
  _check(batch.count == 5);
  result['phase'] = 'probe';
  await _checkProbe(service, result);
  result['phase'] = 'ws_probe';
  await checkPersonalWsProbe(service, result);
  result['phase'] = 'xhttp_probe';
  await _checkXhttpProbe(service, result);
  _check(cases.values.every((v) => v == 'pass'));
}

const _host = 'cp.cloudflare.com';
final _expected = [
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  64,
  0,
  128,
  0,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
  1,
  1,
  187,
  2,
  _host.length,
  ...ascii.encode(_host),
];
// Single-use loopback fixture. Only the exact VLESS test identifier and
// cp.cloudflare.com:443 are accepted. The application is responsible for TLS.
Future<void> _checkProbe(PersonalServersService service, _Json result) async {
  final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = listener.port;
  final marks = <String, Object>{'accepted': false, 'handshake': false};
  result['probe'] = marks;
  Socket? local;
  Socket? remote;
  final finished = Completer<void>();
  final sub = listener.listen((socket) async {
    if (local != null) {
      socket.destroy();
      return;
    }
    local = socket;
    marks['accepted'] = true;
    final buffer = <int>[];
    try {
      await for (final chunk in socket) {
        if (remote == null) {
          buffer.addAll(chunk);
          if (buffer.length < _expected.length) continue;
          if (!listEquals(buffer.take(_expected.length).toList(), _expected)) break;
          marks['handshake'] = true;
          final upstream = await Socket.connect(_host, 443, timeout: const Duration(seconds: 5));
          remote = upstream;
          socket.add([0, 0]);
          upstream.listen(socket.add, onDone: socket.destroy, onError: (Object _) => socket.destroy());
          upstream.add(buffer.sublist(_expected.length));
        } else {
          remote!.add(chunk);
        }
      }
    } catch (_) {
      marks['relay_error'] = true;
    } finally {
      remote?.destroy();
      socket.destroy();
      finished.complete();
    }
  });
  final String config;
  try {
    final draft = await service.prepare(const [], 'vless://$_uuid@127.0.0.1:$port#Probe');
    config = draft.parameters(0);
    marks['direct_rejected'] = await probePersonalServer('{"type":"direct"}') == -3;
    marks['https_ms'] = await probePersonalServer(config);
  } finally {
    await listener.close();
    await sub.cancel();
    local?.destroy();
    remote?.destroy();
    if (local != null) await finished.future.timeout(const Duration(seconds: 1), onTimeout: () {});
  }
  marks['closed'] = await probePersonalServer(config);
  _check(
    marks['direct_rejected'] == true &&
        marks['handshake'] == true &&
        (marks['https_ms']! as int) > 0 &&
        marks['closed'] == -1,
  );
}

// Separate loopback ports emulate Xray packet-up. The original JSON has a
// different host, path and headers on the download side. Observe actual HTTP
// requests, not just the serialized options. Only relay our test destination.
Future<void> _checkXhttpProbe(PersonalServersService service, _Json result) async {
  final up = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final down = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final marks = <String, Object>{'get': false, 'post': false, 'handshake': false};
  result['xhttp_probe'] = marks;
  final download = Completer<HttpRequest>();
  Socket? remote;
  var stopped = false;
  try {
    final source = _xhttp
        .replaceFirst('"xh.example","port":443', '"127.0.0.1","port":${up.port}')
        .replaceFirst('"download.example","port":8443', '"127.0.0.1","port":${down.port}')
        .replaceFirst('"security":"tls","tlsSettings":{"serverName":"front.example"},', '')
        .replaceFirst('"security":"tls","tlsSettings":{"serverName":"down.example"},', '')
        .replaceFirst('"host":"down.example"', '"host":"down.example","headers":{"X-Check":"Down"}');
    final draft = await service.prepare(const [], source);
    final node = jsonDecode(draft.parameters(0)) as _Json;
    final dl = (node['transport'] as _Json)['downloadSettings'] as _Json;
    _check(
      node['server'] == '127.0.0.1' &&
          node['server_port'] == up.port &&
          dl['server'] == '127.0.0.1' &&
          dl['server_port'] == down.port,
    );

    down.listen((req) {
      final path = req.uri.pathSegments;
      if (!download.isCompleted &&
          req.method == 'GET' &&
          req.headers.host == 'down.example' &&
          req.headers.value('X-Check') == 'Down' &&
          path.length == 2 &&
          path.first == 'download') {
        marks['get'] = true;
        req.response.bufferOutput = false;
        download.complete(req);
      } else {
        req.response.statusCode = 400;
        unawaited(req.response.close());
      }
    });

    Future<void> relay() async {
      var sequence = 0;
      final buffer = <int>[];
      try {
        await for (final req in up) {
          final get = await download.future.timeout(const Duration(seconds: 2));
          final path = req.uri.pathSegments;
          _check(
            req.method == 'POST' &&
                req.headers.host == 'cdn.example' &&
                req.headers.value('X-Check') == 'ok' &&
                path.length == 3 &&
                path.first == 'stream' &&
                path[1] == get.uri.pathSegments[1] &&
                path[2] == (sequence++).toString(),
          );
          marks['post'] = true;
          await for (final chunk in req) {
            _check(buffer.length + chunk.length <= 65536);
            buffer.addAll(chunk);
          }
          req.response.contentLength = 0;
          await req.response.close();
          if (remote == null) {
            if (buffer.length < _expected.length) continue;
            _check(listEquals(buffer.take(_expected.length).toList(), _expected));
            buffer.removeRange(0, _expected.length);
            marks['handshake'] = true;
            final socket = await Socket.connect(_host, 443, timeout: const Duration(seconds: 5));
            if (stopped) {
              socket.destroy();
              return;
            }
            remote = socket;
            get.response.add([0, 0]);
            unawaited(get.response.addStream(socket).catchError((Object _) {}));
          }
          remote!.add(List<int>.of(buffer));
          buffer.clear();
        }
      } catch (_) {
        if (!stopped) marks['relay_error'] = true;
      }
    }

    unawaited(relay());
    marks['https_ms'] = await probePersonalServer(draft.parameters(0));
    _check(
      marks['get'] == true && marks['post'] == true && marks['handshake'] == true && (marks['https_ms']! as int) > 0,
    );
  } finally {
    stopped = true;
    remote?.destroy();
    await up.close(force: true);
    await down.close(force: true);
  }
}
