import 'dart:convert';

import 'package:zeon/features/profile/personal/personal_server.dart';

typedef _Json = Map<String, dynamic>;

const _mismatch = FormatException('При импорте изменились параметры сервера. Проверьте конфигурацию.');

_Json _map(dynamic value) => value == null ? const {} : value as _Json;
String _key(String key) => key.toLowerCase().replaceAll('_', '');

void _require(bool condition) {
  if (!condition) throw _mismatch;
}

// Canonical JSON may omit defaults, emit single-element lists as a scalar or
// serialize a single XHTTP range endpoint as "n-n".
void _check(dynamic source, dynamic target, {bool range = false}) {
  dynamic expected = source;
  dynamic actual = target;
  if (expected == null || expected == '') return;
  if (actual is List && actual.length == 1 && expected is! List) actual = actual.single;
  if (expected is List && expected.length == 1 && actual is! List) expected = expected.single;
  if (expected is _Json) {
    final data = _map(actual);
    for (final item in expected.entries) {
      _check(item.value, data[item.key], range: range);
    }
    return;
  }
  if (actual == null && (expected == false || expected == 0)) return;
  if (range && actual == '$expected-$expected') return;
  _require(expected.toString() == actual.toString());
}

void _headers(dynamic value, dynamic actual) {
  final expected = _map(value is String ? jsonDecode(value) : value);
  final headers = _map(actual).map((k, v) => MapEntry(k.toLowerCase(), v));
  for (final h in expected.entries) {
    _check(h.value, headers[h.key.toLowerCase()]);
  }
}

void _tls(_Json input, _Json tls, String? security) {
  _require((tls['enabled'] == true) == (security == 'tls' || security == 'reality'));
  _check(input['sni'] ?? input['serverName'], tls['server_name']);
  final pin = input['pinnedpeercertsha256'] ?? input['pinsha256'];
  _check(pin, tls['pinned_peer_cert_sha256']);
  final allow = input['insecure'] ?? input['allowinsecure'] ?? input['allowInsecure'];
  _require((tls['insecure'] == true) == (pin == null && const {'1', 'true'}.contains(allow?.toString())));
  final reality = _map(tls['reality']);
  _require((reality['enabled'] == true) == (security == 'reality'));
  if (security == 'reality') {
    _check(input['pbk'] ?? input['publicKey'], reality['public_key']);
    _check(input['sid'] ?? input['shortId'], reality['short_id'] ?? '');
  }
  // QUIC uses the HTTP/3 TLS stack instead of uTLS.
  final alpn = tls['alpn'];
  if (alpn != 'h3' && !(alpn is List && alpn.contains('h3'))) {
    _check(input['fp'] ?? input['fingerprint'], _map(tls['utls'])['fingerprint']);
  }
  final ech = _map(tls['ech']);
  final value = input['ech'];
  _require((ech['enabled'] == true) == (value != null && value != '0'));
  if (value is String && value.length > 5) {
    _check('-----BEGIN ECH CONFIGS-----\n$value\n-----END ECH CONFIGS-----', ech['config']);
  }
  final requested = input['alpn'];
  if (requested != null && requested != '') {
    final protocols = requested is String ? requested.split(',') : (requested as List).cast<String>();
    // The core narrows a list to the one protocol required by the transport.
    // It must never substitute a protocol outside the list the user supplied.
    final required = switch (input['net'] ?? input['type']) {
      'ws' || 'httpupgrade' => 'http/1.1',
      'grpc' => 'h2',
      'quic' => 'h3',
      _ => null,
    };
    if (required != null) _require(protocols.contains(required));
    _check(required ?? protocols, alpn);
  }
}

void _xhttp(_Json options, _Json actual) {
  for (final entry in options.entries) {
    if (entry.key == 'headers') {
      _headers(entry.value, actual['headers']);
    } else if (entry.key == 'downloadSettings') {
      final settings = _map(entry.value);
      final download = _map(actual['downloadSettings']);
      _require(download.isNotEmpty);
      _check(settings['address'], download['server']);
      _check(settings['port'], download['server_port']);
      final security = settings['security'] as String?;
      _tls(_map(settings['tlsSettings'] ?? settings['realitySettings']), _map(download['tls']), security);
      final nested = _map(settings['xhttpSettings'] ?? settings['splithttpSettings']);
      _xhttp({
        for (final e in settings.entries)
          if (!const {
            'address',
            'port',
            'network',
            'security',
            'tlsSettings',
            'realitySettings',
            'xhttpSettings',
            'splithttpSettings',
          }.contains(e.key))
            e.key: e.value,
        for (final field in nested.entries)
          if (field.key != 'extra' && field.key != 'mode') field.key: field.value,
        ..._map(nested['extra']),
      }, download);
    } else {
      _check(entry.value, actual[entry.key], range: true);
    }
  }
}

void _transport(_Json input, _Json transport) {
  final type = input['net'] ?? input['type'];
  final network = switch (type) {
    null || '' || 'none' || 'raw' || 'tcp' => input['headertype'] == 'http' ? 'http' : null,
    'splithttp' => 'xhttp',
    _ => type,
  };
  _require(transport['type'] == network);
  final path = input['path'] as String?;
  if (network == 'grpc') {
    _check(input['servicename'] ?? path, transport['service_name']);
    _check(input['authority'], transport['authority']);
    return;
  }
  if (network == 'xhttp') {
    _check(input['mode'], transport['mode']);
    if (input['extra'] case final String extra) _xhttp(_map(jsonDecode(extra)), transport);
  }
  if (network == null || network == 'quic') return;
  final headers = _map(transport['headers']);
  _check(input['host'], transport['host'] ?? headers['Host'] ?? headers['host']);
  _headers(input['headers'], headers);
  if (path == null || path.isEmpty) return;
  if (network == 'ws' || network == 'httpupgrade') {
    final parsed = Uri.parse(path.startsWith('/') ? path : '/$path');
    final expected = {...parsed.queryParameters};
    if (network == 'ws' && expected.containsKey('ed')) {
      _check(expected.remove('ed'), transport['max_early_data'] ?? 0);
    }
    final out = Uri.parse(transport['path'] as String);
    _require(parsed.path == out.path && expected.length == out.queryParameters.length);
    for (final q in expected.entries) {
      _require(q.value == out.queryParameters[q.key]);
    }
  } else {
    _check(path, transport['path']);
  }
}

/// A successful parser result alone cannot detect skipped options, reordered
/// entries or a silent downgrade to raw TCP. Never attach a URI to an error.
void verifyPersonalOutbound(PersonalServer server, _Json node) {
  try {
    final type = server.protocol == 'hy2' ? 'hysteria2' : server.protocol;
    _require(
      node['type'] == type &&
          node['server_port'] == server.port &&
          (node['server'] as String).toLowerCase() == server.host.toLowerCase() &&
          (node['detour'] ?? '') == '',
    );
    final input = server.coreInput;
    final _Json params;
    if (type == 'vmess') {
      final vm = _map(jsonDecode(utf8.decode(base64Decode(input.substring(8)))));
      params = vm.map((k, v) => MapEntry(_key(k), v));
      _check(params['id'], node['uuid']);
      _check(params['scy'], node['security']);
      _check(params['aid'], node['alter_id'] ?? 0);
    } else {
      final uri = Uri.parse(input);
      params = uri.queryParameters.map((k, v) => MapEntry(_key(k), v));
      final login = Uri.decodeComponent(uri.userInfo);
      if (type == 'shadowsocks') {
        final split = login.indexOf(':');
        _require(
          split > 0 && node['method'] == login.substring(0, split) && node['password'] == login.substring(split + 1),
        );
      } else if (type == 'vless') {
        _require(node['uuid'] == login);
      } else {
        _require(login.isNotEmpty && node['password'] == login);
      }
    }
    final security = type == 'hysteria2' ? 'tls' : (params['security'] ?? params['tls']) as String?;
    _tls(params, _map(node['tls']), security);
    _transport(params, _map(node['transport']));
    _check(params['flow'], node['flow']);
    _check(params['xrayhello'], node['xray_hello']);
    _check(params['packetencoding'], node['packet_encoding']);
    _check(params['obfs'], _map(node['obfs'])['type']);
    _check(params['obfs-password'], _map(node['obfs'])['password']);
  } catch (_) {
    throw _mismatch;
  }
}
