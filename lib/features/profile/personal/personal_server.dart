import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:zeon/features/profile/data/profile_parser.dart';

typedef _Json = Map<String, dynamic>;

/// One manually supplied endpoint. [source], [coreInput] and [identity] contain
/// credentials. Never display them in errors, logs or profile metadata.
final class PersonalServer {
  const PersonalServer._(this.name, this.protocol, this.host, this.port, this.source, this.coreInput, this.identity);

  static const maxNameLength = 64;
  static const maxServers = 100;
  static const _maxBytes = 256 * 1024;

  final String name;
  final String protocol;
  final String host;
  final int port;
  final String source;
  final String coreInput;
  final String identity;

  PersonalServer renamed(String name) {
    final label = _checkName(name);
    if (protocol == 'vless') return PersonalServer._namedVless(identity, label, host, port);
    return PersonalServer._xray(jsonDecode(source) as _Json, label);
  }

  /// Parse locally. Never pass a pasted document or URL to the subscription
  /// parser: it has a broader input contract (including Base64 and headers).
  static List<PersonalServer> parse(String text) {
    if (text.length > _maxBytes || utf8.encode(text).length > _maxBytes) throw _tooLarge;
    final input = text.trim();
    if (input.isEmpty) throw const FormatException('Вставьте ссылку VLESS или конфигурацию сервера в JSON.');
    try {
      final result = <PersonalServer>[];
      var bytes = 0;
      void add(PersonalServer server) {
        if (result.length >= maxServers) throw _tooMany;
        bytes += utf8.encode(server.source).length;
        if (bytes > _maxBytes) throw _tooLarge;
        result.add(server);
      }

      if (input.startsWith('{') || input.startsWith('[')) {
        final data = jsonDecode(input);
        for (final item in data is List ? data : [data]) {
          final root = _object(item);
          if (root.keys.any(_forbidden.hasMatch)) throw _links;
          final outbounds = root['outbounds'] as List? ?? [root];
          final before = result.length;
          for (final outbound in outbounds) {
            final node = _object(outbound);
            final protocol = node['protocol'] ?? node['type'];
            if (const {'blackhole', 'freedom', 'dns', 'direct', 'block', 'selector', 'urltest'}.contains(protocol)) {
              continue;
            }
            // ray2sing exports a transient numeric index after the display
            // name. Strip only that suffix, never selectors such as §hide§.
            final label = ((root['remarks'] ?? root['name'] ?? node['tag']) as String?)?.trim().replaceFirst(
              RegExp(r'\s+§\s*[0-9]+$'),
              '',
            );
            _checkFields(node);
            if (node['type'] != null) {
              add(PersonalServer._singBox(node, label));
            } else {
              for (final leaf in _splitPeers(node)) {
                add(PersonalServer._xray(leaf, label));
              }
            }
          }
          if (result.length == before) throw _unsupported;
        }
      } else {
        for (final raw in const LineSplitter().convert(input)) {
          final line = raw.trim();
          if (line.isEmpty) continue;
          if (!line.toLowerCase().startsWith('vless://')) throw _links;
          add(PersonalServer._vless(line));
        }
      }
      if (result.isEmpty) throw _invalid;
      return result;
    } on _InputError {
      rethrow;
    } catch (_) {
      // Dart URI/JSON errors include the offending input. Never relay them.
      throw _invalid;
    }
  }

  factory PersonalServer._vless(String input) {
    if (RegExp('%(?![a-fA-F0-9]{2})').hasMatch(input) || _control.hasMatch(input)) throw _invalid;
    final uri = Uri.parse(input);
    if (uri.scheme != 'vless' || !uri.hasPort || (uri.path.isNotEmpty && uri.path != '/')) throw _invalid;
    _checkEndpoint(uri.host, uri.port);
    final id = uri.userInfo.toLowerCase();
    if (!_uuid.hasMatch(id)) throw _invalid;
    // Match ray2sing.ParseUrl's lookup keys; transport values are case-sensitive.
    final params = SplayTreeMap<String, String>();
    for (final entry in uri.queryParametersAll.entries) {
      final key = entry.key.toLowerCase().replaceAll('_', '');
      if (!_parameters.contains(key)) throw _unsupported;
      if (entry.value.length != 1 || params.containsKey(key)) throw _invalid;
      final value = entry.value.single;
      if (_control.hasMatch(value) || value.contains('://')) throw _links;
      params[key] = value;
    }
    if (params['encryption'] == 'none') params.remove('encryption');
    if (params['security'] == 'none') params.remove('security');
    if (params['type'] == 'tcp' || params['type'] == 'raw') params.remove('type');
    if (params['headertype'] == 'none') params.remove('headertype');
    if (params.containsKey('encryption') ||
        !const {null, 'tls', 'reality'}.contains(params['security']) ||
        !const {null, 'ws', 'grpc', 'http', 'httpupgrade', 'quic', 'xhttp', 'splithttp'}.contains(params['type'])) {
      throw _unsupported;
    }
    if (params['security'] == 'reality') {
      final key = params['pbk'] ?? '';
      if (!RegExp(r'^[\w-]{43}$').hasMatch(key) ||
          base64Url.decode('$key=').every((b) => b == 0) ||
          !RegExp(r'^(?:[\da-fA-F]{2}){0,8}$').hasMatch(params['sid'] ?? '')) {
        throw _invalid;
      }
    } else if (params.containsKey('pbk') || params.containsKey('sid')) {
      throw _invalid;
    }
    if (params['extra'] case final String extra) {
      if (!const {'xhttp', 'splithttp'}.contains(params['type'])) throw _unsupported;
      _checkFields(_object(jsonDecode(extra)));
    }
    final identity = Uri(
      scheme: 'vless',
      userInfo: id,
      host: uri.host,
      port: uri.port,
      queryParameters: params.isEmpty ? null : params,
    ).toString();
    final name = Uri.decodeComponent(uri.fragment).trim();
    return PersonalServer._namedVless(identity, _checkName(name.isEmpty ? uri.host : name), uri.host, uri.port);
  }

  factory PersonalServer._namedVless(String identity, String name, String host, int port) {
    final link = '$identity#${Uri.encodeComponent(name)}';
    return PersonalServer._(name, 'vless', host, port, link, link, identity);
  }

  // Split before conversion so a malformed member can never be silently
  // skipped by the subscription-oriented Xray adapter.
  static Iterable<_Json> _splitPeers(_Json node) sync* {
    final settings = _object(node['settings']);
    final field = switch (node['protocol']) {
      'vmess' || 'vless' => 'vnext',
      'trojan' || 'shadowsocks' => 'servers',
      'hy2' || 'hysteria2' || 'hysteria' => null,
      _ => throw _unsupported,
    };
    final peers = settings[field] as List? ?? [settings];
    if (peers.isEmpty) throw _invalid;
    for (final item in peers) {
      final peer = _object(item);
      final users = peer['users'] as List?;
      if (users != null && (users.isEmpty || field != 'vnext')) throw _invalid;
      for (final user in users ?? [null]) {
        final member = users == null
            ? peer
            : {
                ...peer,
                'users': [_object(user)],
              };
        yield {
          'protocol': node['protocol'],
          'settings': field != null && settings.containsKey(field)
              ? {
                  ...settings,
                  field: [member],
                }
              : member,
          if (node['streamSettings'] != null) 'streamSettings': node['streamSettings'],
          if (node['proxySettings'] != null) 'proxySettings': node['proxySettings'],
        };
      }
    }
  }

  factory PersonalServer._xray(_Json node, String? label) {
    final data = _object(node['settings']);
    final peers = data['vnext'] ?? data['servers'];
    final peer = peers == null ? data : _object((peers as List).single);
    final host = (peer['address'] as String).toLowerCase();
    final port = int.parse(peer['port'].toString());
    _checkEndpoint(host, port);
    final name = _checkName(label == null || label.trim().isEmpty ? host : label);
    final source = jsonEncode({...node, 'tag': name});
    final converted = ProfileParser.normalizeContentForCoreImport(source);
    if (converted.isEmpty || converted.contains('\n')) throw _unsupported;
    // Uri(fragment: ...) preserves valid %-escapes. JSON labels are literal,
    // so explicitly encode them once when creating a URI.
    final link = converted.startsWith('vmess://')
        ? converted
        : '${converted.split('#').first}#${Uri.encodeComponent(name)}';
    if (link.startsWith('vless://')) return PersonalServer._vless(link);
    final protocol = node['protocol'] as String;
    final String identity;
    if (link.startsWith('vmess://')) {
      final config = _object(jsonDecode(utf8.decode(base64Decode(link.substring(8)))))..remove('ps');
      if (!_uuid.hasMatch(config['id'] as String)) throw _invalid;
      identity = jsonEncode(config);
    } else {
      final uri = Uri.parse(link);
      if (!const {'ss', 'trojan', 'hy2', 'hysteria'}.contains(uri.scheme)) throw _unsupported;
      if (uri.userInfo.isEmpty && (uri.queryParameters['auth'] ?? '').isEmpty) throw _invalid;
      identity = uri.removeFragment().toString();
    }
    return PersonalServer._(name, protocol, host, port, source, link, identity);
  }

  // Project only supported sing-box VLESS fields into the same URI pathway.
  // Reject dialers, detours, files and unknown options rather than passing
  // arbitrary sing-box JSON to the native core.
  factory PersonalServer._singBox(_Json node, String? label) {
    if (node['type'] != 'vless') throw _unsupported;
    _only(node, {'type', 'tag', 'server', 'server_port', 'uuid', 'flow', 'packet_encoding', 'tls', 'transport'});
    final tls = _object(node['tls'] ?? <String, dynamic>{});
    _only(tls, {'enabled', 'server_name', 'insecure', 'alpn', 'utls', 'reality'});
    final reality = _object(tls['reality'] ?? <String, dynamic>{});
    _only(reality, {'enabled', 'public_key', 'short_id'});
    final utls = _object(tls['utls'] ?? <String, dynamic>{});
    _only(utls, {'enabled', 'fingerprint'});
    final transport = _object(node['transport'] ?? <String, dynamic>{});
    _only(transport, {'type', 'path', 'host', 'headers', 'service_name', 'authority'});
    final headers = _object(transport['headers'] ?? <String, dynamic>{});
    _only(headers, {'Host', 'host'});
    if (tls.isNotEmpty && tls['enabled'] != true) throw _unsupported;
    if (reality.isNotEmpty && reality['enabled'] != true) throw _unsupported;
    final params = <String, dynamic>{
      'flow': node['flow'],
      'packetEncoding': node['packet_encoding'],
      'type': transport['type'],
      'path': transport['path'],
      'host': transport['host'] ?? headers['Host'] ?? headers['host'],
      'serviceName': transport['service_name'],
      'authority': transport['authority'],
      if (tls.isNotEmpty) 'security': reality.isNotEmpty ? 'reality' : 'tls',
      'sni': tls['server_name'],
      if (tls['insecure'] == true) 'insecure': '1',
      'alpn': (tls['alpn'] as List?)?.cast<String>().join(','),
      if (utls['enabled'] == true) 'fp': utls['fingerprint'],
      'pbk': reality['public_key'],
      'sid': reality['short_id'],
    }..removeWhere((_, v) => v == null || v == '');
    final uri = Uri(
      scheme: 'vless',
      userInfo: node['uuid'] as String,
      host: node['server'] as String,
      port: node['server_port'] as int,
      queryParameters: params.cast<String, String>(),
    );
    return PersonalServer._vless('$uri#${Uri.encodeComponent(label ?? '')}');
  }
}

_Json _object(dynamic value) => value is _Json ? value : throw _invalid;

void _only(_Json value, Set<String> allowed) {
  if (!allowed.containsAll(value.keys)) throw _unsupported;
}

void _checkFields(dynamic value, [int depth = 0]) {
  if (depth > 24) throw _invalid;
  if (value is List) {
    for (final item in value) {
      _checkFields(item, depth + 1);
    }
  } else if (value is _Json) {
    for (final entry in value.entries) {
      if (_forbidden.hasMatch(entry.key)) throw _unsupported;
      _checkFields(entry.value, depth + 1);
    }
  } else if (value is String && (_control.hasMatch(value) || value.contains('://'))) {
    throw _links;
  }
}

void _checkEndpoint(String host, int port) {
  if (port < 1 || port > 65535 || host.isEmpty || host.length > 253) throw _invalid;
  if (InternetAddress.tryParse(host) != null) return;
  if (RegExp(r'^[0-9.]+$').hasMatch(host) || !host.split('.').every(_domainLabel.hasMatch)) throw _invalid;
}

String _checkName(String input) {
  final value = input.trim();
  if (value.isEmpty || value.runes.length > PersonalServer.maxNameLength) {
    throw const _InputError('Введите название от 1 до 64 символов.');
  }
  if (_control.hasMatch(value) || _reserved.hasMatch(value) || value.contains('://')) {
    throw const _InputError('Это название недоступно. Выберите другое имя сервера.');
  }
  return value;
}

final _control = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]');
final _domainLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$', caseSensitive: false);
final _uuid = RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$', caseSensitive: false);
final _reserved = RegExp(
  r'§|приобретите доступ|buy access|purchase access|upgrade|авто\s*\||^(select|selector|auto|автовыбор|lowest|balance|urltest|round-?robin|direct|block|bypass|🔒 WARP)$',
  caseSensitive: false,
);
final _forbidden = RegExp(
  r'url$|file$|_path$|subscription|provider|^detour$|^dialerProxy$|^masterKeyLog$|^privateKey$',
  caseSensitive: false,
);
const _parameters = {
  'encryption',
  'security',
  'type',
  'headertype',
  'sni',
  'fp',
  'allowinsecure',
  'insecure',
  'pbk',
  'sid',
  'spx',
  'alpn',
  'flow',
  'packetencoding',
  'servicename',
  'authority',
  'host',
  'path',
  'mode',
  'extra',
  'ech',
  'xrayhello',
  'pinnedpeercertsha256',
  'pinsha256',
};

class _InputError extends FormatException {
  const _InputError(super.message);
}

const _invalid = _InputError('Проверьте адрес сервера, порт, ключ и формат конфигурации.');
const _unsupported = _InputError('Конфигурация не поддерживается. Вставьте настройки отдельного сервера.');
const _links = _InputError('Ссылки на подписки не поддерживаются. Вставьте VLESS или JSON сервера.');
const _tooMany = _InputError('За один раз можно добавить до 100 серверов.');
const _tooLarge = _InputError('Слишком большой объём данных. Вставьте до 256 КБ за один раз.');
