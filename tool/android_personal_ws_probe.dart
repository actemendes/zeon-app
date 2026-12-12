import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:zeon/features/profile/personal/personal_probe.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';

// Single-use loopback WebSocket with exactly one permitted VLESS destination.
// Verify the upgrade on the wire, including fields the parser used to lose.
Future<void> checkPersonalWsProbe(PersonalServersService service, Map<String, dynamic> result) async {
  const id = '00000000-0000-4000-8000-000000000001';
  const destination = 'cp.cloudflare.com';
  const host = 'cdn.example';
  const path = '/app';
  final expected = [
    0,
    ...const [0, 0, 0, 0, 0, 0, 64, 0, 128, 0, 0, 0, 0, 0, 0, 1],
    ...const [0, 1, 1, 187, 2], // no extensions, TCP, port 443, domain
    destination.length,
    ...ascii.encode(destination),
  ];
  final marks = <String, Object>{'host': false, 'header': false, 'path': false, 'handshake': false};
  result['ws_probe'] = marks;
  final listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  WebSocket? local;
  Socket? remote;
  var accepted = false;
  var stopped = false;
  final finished = Completer<void>();
  final subscription = listener.listen((request) async {
    if (accepted || stopped) {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }
    accepted = true;
    try {
      marks['host'] = request.headers.value(HttpHeaders.hostHeader) == host;
      marks['header'] = request.headers.value('X-Check') == 'Required';
      marks['path'] = request.uri.toString() == path;
      if (marks['host'] != true ||
          marks['header'] != true ||
          marks['path'] != true ||
          !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      local = socket;
      if (stopped) return;
      final buffer = <int>[];
      await for (final chunk in socket) {
        if (chunk is! List<int> || stopped) break;
        if (remote != null) {
          remote!.add(chunk);
          continue;
        }
        buffer.addAll(chunk);
        if (buffer.length < expected.length) continue;
        if (!listEquals(buffer.take(expected.length).toList(), expected)) break;
        marks['handshake'] = true;
        final upstream = await Socket.connect(destination, 443, timeout: const Duration(seconds: 5));
        remote = upstream;
        if (stopped) break;
        socket.add([0, 0]);
        upstream.listen(socket.add, onDone: socket.close, onError: (Object _) => socket.close());
        if (buffer.length > expected.length) upstream.add(buffer.sublist(expected.length));
      }
    } catch (_) {
      marks['relay_error'] = true;
    } finally {
      remote?.destroy();
      unawaited(local?.close());
      finished.complete();
    }
  });
  try {
    final draft = await service.prepare(
      const [],
      jsonEncode({
        'protocol': 'vless',
        'tag': 'QA-WS-Probe',
        'settings': {
          'vnext': [
            {
              'address': '127.0.0.1',
              'port': listener.port,
              'users': [
                {'id': id},
              ],
            },
          ],
        },
        'streamSettings': {
          'network': 'ws',
          'wsSettings': {
            'path': path,
            'headers': {'Host': host, 'X-Check': 'Required'},
          },
        },
      }),
    );
    final elapsed = await probePersonalServer(draft.parameters(0));
    marks['https_ms'] = elapsed;
    if (elapsed <= 0 || marks['handshake'] != true) throw StateError('Personal WebSocket probe failed');
  } finally {
    stopped = true;
    remote?.destroy();
    unawaited(local?.close());
    await listener.close(force: true);
    await subscription.cancel();
    if (accepted) await finished.future.timeout(const Duration(seconds: 1), onTimeout: () {});
  }
}
