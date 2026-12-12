part of 'personal_server.dart';

/// A single URI only. No fetch, subscription metadata, or arbitrary encoded
/// documents. Decode Base64 strictly inside the SS and VMess schemes.
PersonalServer _parseLink(String input, {String? label, bool fromXray = false}) {
  if (_control.hasMatch(input) || RegExp('%(?![a-fA-F0-9]{2})').hasMatch(input)) throw _invalid;
  final start = input.indexOf('://');
  if (start < 1) throw _links;
  final scheme = input.substring(0, start).toLowerCase();
  final payload = input.substring(start + 3);
  if (payload.contains('://')) throw _links;
  if (scheme == 'vmess') return _vmess(payload, label);
  if (!const {'vless', 'trojan', 'ss', 'hy2', 'hysteria2'}.contains(scheme)) throw _links;
  final uri = scheme == 'ss' ? _ssUri(payload) : Uri.parse(input);
  if (!uri.hasAuthority ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      (!uri.hasPort && scheme != 'hy2' && scheme != 'hysteria2' && scheme != 'trojan')) {
    throw _invalid;
  }
  final port = uri.hasPort ? uri.port : 443;
  _checkEndpoint(uri.host, port);
  final rawName = (label ?? Uri.decodeComponent(uri.fragment)).trim();
  final name = _checkName(rawName.isEmpty ? uri.host : rawName);
  final params = SplayTreeMap<String, String>();
  for (final e in uri.queryParametersAll.entries) {
    final key = e.key.toLowerCase().replaceAll('_', '');
    if (e.value.length != 1 || params.containsKey(key)) throw _invalid;
    _checkFields(e.value.single);
    params[key] = e.value.single;
  }
  final auth = Uri.decodeComponent(uri.userInfo);
  if (auth.isEmpty) throw _invalid;
  _checkFields(auth);
  final String protocol;
  final String user;
  switch (scheme) {
    case 'ss':
      if (params.isNotEmpty) throw _unsupported;
      protocol = 'shadowsocks';
      user = uri.userInfo;
    case 'hy2':
    case 'hysteria2':
      _only(params, {
        'sni',
        'hostname',
        'obfs',
        'obfs-password',
        'insecure',
        'ech',
        'pinnedpeercertsha256',
        'pinsha256',
      });
      if (params.containsKey('hostname')) {
        if (params.containsKey('sni')) throw _invalid;
        params['sni'] = params.remove('hostname')!;
      }
      if (params.containsKey('obfs') || params.containsKey('obfs-password')) {
        if (params['obfs'] != 'salamander' || (params['obfs-password'] ?? '').isEmpty) throw _unsupported;
      }
      if (!const {null, '0', '1'}.contains(params['ech'])) throw _unsupported;
      if (params.containsKey('insecure')) params['insecure'] = _flag(params['insecure']!);
      protocol = 'hysteria2';
      user = Uri.encodeComponent(auth);
    case 'trojan':
      // Shared Trojan links default to TLS. An explicit Xray stream without
      // security must stay plaintext, even when subsequently re-edited.
      params.putIfAbsent('security', () => fromXray ? 'none' : 'tls');
      _transport(params, 'trojan');
      protocol = 'trojan';
      user = Uri.encodeComponent(auth);
    default:
      if (!_uuid.hasMatch(auth)) throw _invalid;
      _transport(params, 'vless');
      protocol = 'vless';
      user = auth.toLowerCase();
  }
  final uriScheme = scheme == 'hysteria2' ? 'hy2' : scheme;
  final identity = Uri(
    scheme: uriScheme,
    userInfo: user,
    host: uri.host,
    port: port,
    queryParameters: params.isEmpty ? null : params,
  ).toString();
  final suffix = '#${Uri.encodeComponent(name)}';
  final coreInput = '$identity$suffix';
  final source = protocol == 'shadowsocks'
      ? '${Uri(scheme: 'ss', userInfo: base64UrlEncode(utf8.encode(auth)).replaceAll('=', ''), host: uri.host, port: port)}$suffix'
      : coreInput;
  return PersonalServer._(name, protocol, uri.host, port, source, coreInput, identity);
}

String _decode64(String text) => utf8.decode(base64Decode(base64Url.normalize(text)));

/// Accept SIP002, the older Base64(method:password@host:port) form, and
/// separately escaped method:password. Never normalize the encoded text as
/// a host, as that would lowercase case-sensitive Base64 credentials.
Uri _ssUri(String value) {
  final end = value.indexOf(RegExp('[?#]'));
  final body = end < 0 ? value : value.substring(0, end);
  final suffix = end < 0 ? '' : value.substring(end);
  final legacy = !body.contains('@');
  final raw = legacy ? _decode64(Uri.decodeComponent(body)) : body;
  final at = raw.lastIndexOf('@');
  if (at <= 0 || raw.substring(at + 1).contains(RegExp('[?#@]'))) throw _invalid;
  final info = raw.substring(0, at);
  final credentials = legacy
      ? info
      : info.contains(':')
      ? Uri.decodeComponent(info)
      : _decode64(Uri.decodeComponent(info));
  final split = credentials.indexOf(':');
  if (split <= 0 || split == credentials.length - 1) throw _invalid;
  final method = credentials.substring(0, split).toLowerCase();
  final password = credentials.substring(split + 1);
  _checkFields(password);
  if (!const {
    'aes-128-gcm',
    'aes-192-gcm',
    'aes-256-gcm',
    'chacha20-ietf-poly1305',
    'xchacha20-ietf-poly1305',
    '2022-blake3-aes-128-gcm',
    '2022-blake3-aes-256-gcm',
    '2022-blake3-chacha20-poly1305',
  }.contains(method)) {
    throw _unsupported;
  }
  if (method.startsWith('2022-')) {
    final size = method.contains('aes-128') ? 16 : 32;
    for (final secret in password.split(':')) {
      if (base64Decode(secret).length != size) throw _invalid;
    }
  }
  return Uri.parse('ss://$method:${Uri.encodeComponent(password)}@${raw.substring(at + 1)}$suffix');
}

String _flag(String value) => switch (value) {
  'true' || '1' => '1',
  'false' || '0' => '0',
  _ => throw _invalid,
};

const _xhttpTypes = {'xhttp', 'splithttp'};

void _transport(Map<String, String> params, String protocol) {
  _only(params, _parameters);
  if (params['encryption'] == 'none') params.remove('encryption');
  if (params['security'] == 'none' && protocol != 'trojan') params.remove('security');
  if (params['type'] == 'tcp' || params['type'] == 'raw') params.remove('type');
  if (params['headertype'] == 'none') params.remove('headertype');
  final type = params['type'];
  final security = params['security'];
  // ray2sing treats an ECH key as enabled even when the value says "off".
  // Normalize switches before constructing the URI or VMess payload.
  switch (params['ech']) {
    case 'false' || '0' || '':
      params.remove('ech');
    case 'true':
      params['ech'] = '1';
    case final String value when value != '1':
      if (value.length <= 5 || base64Decode(value).isEmpty) throw _unsupported;
  }
  if (params.containsKey('spx')) {
    // sing-box has no configurable REALITY spider path.
    if (security != 'reality' || !const {'', '/'}.contains(params['spx'])) throw _unsupported;
    params.remove('spx');
  }
  if (params.containsKey('encryption') ||
      !const {null, 'none', 'tls', 'reality'}.contains(security) ||
      !const {null, 'ws', 'grpc', 'http', 'httpupgrade', 'quic', ..._xhttpTypes}.contains(type) ||
      (params.containsKey('headertype') && (type != null || params['headertype'] != 'http'))) {
    throw _unsupported;
  }
  if (protocol != 'vless' && const {'xrayhello', 'flow', 'pinnedpeercertsha256', 'pinsha256'}.any(params.containsKey)) {
    throw _unsupported;
  }
  if (protocol == 'trojan' && params.containsKey('packetencoding')) throw _unsupported;
  if ((params.containsKey('servicename') || params.containsKey('authority')) && type != 'grpc') throw _unsupported;
  if (params['servicename'] != null && params['path'] != null && params['path'] != params['servicename']) {
    throw _invalid;
  }
  if (type == 'grpc' && params.containsKey('host')) {
    if (params.containsKey('authority') && params['authority'] != params['host']) throw _invalid;
    params['authority'] = params.remove('host')!;
  }
  if ((type == null && params['headertype'] == null || type == 'quic') &&
      ((params['host'] ?? '').isNotEmpty || (params['path'] ?? '').isNotEmpty)) {
    throw _unsupported;
  }
  if (!const {null, 'packetaddr', 'xudp'}.contains(params['packetencoding'])) throw _unsupported;
  if (params.containsKey('xrayhello') && (security != 'tls' || !const {'ws', 'grpc'}.contains(type))) {
    throw _unsupported;
  }
  if (!const {null, 'xtls-rprx-vision'}.contains(params['flow'])) throw _unsupported;
  if (params.containsKey('insecure') && params.containsKey('allowinsecure')) throw _invalid;
  for (final key in ['insecure', 'allowinsecure']) {
    if (params.containsKey(key)) params[key] = _flag(params[key]!);
  }
  if (security == 'reality') {
    final key = params['pbk'] ?? '';
    if (!RegExp(r'^[\w-]{43}$').hasMatch(key) ||
        base64Url.decode('$key=').every((b) => b == 0) ||
        !RegExp(r'^(?:[\da-fA-F]{2}){0,8}$').hasMatch(params['sid'] ?? '')) {
      throw _invalid;
    }
  } else if (params.containsKey('pbk') || params.containsKey('sid')) {
    throw _invalid;
  }
  if (params['headers'] case final String headers) {
    if (!const {'ws', 'httpupgrade'}.contains(type)) throw _unsupported;
    params['headers'] = jsonEncode(_httpHeaders(_object(jsonDecode(headers))));
  }
  if (params['extra'] case final String extra) {
    if (!_xhttpTypes.contains(type)) throw _unsupported;
    final settings = _object(jsonDecode(extra));
    _checkFields(settings);
    _only(settings, {..._xhttpBase, 'downloadSettings'});
    if (settings.containsKey('downloadSettings')) _checkDownload(_object(settings['downloadSettings']));
  }
  if (params.containsKey('mode') &&
      (!_xhttpTypes.contains(type) ||
          !const {'auto', 'packet-up', 'stream-up', 'stream-one'}.contains(params['mode']))) {
    throw _unsupported;
  }
}

PersonalServer _vmess(String payload, String? label) {
  final hash = payload.indexOf('#');
  final body = hash < 0 ? payload : payload.substring(0, hash);
  final data = _object(jsonDecode(_decode64(Uri.decodeComponent(body))));
  _checkFields(data);
  final values = SplayTreeMap<String, String>();
  for (final entry in data.entries) {
    final k = entry.key.toLowerCase().replaceAll('_', '');
    if (values.containsKey(k)) throw _invalid;
    final v = entry.value;
    if (v is Map && (k == 'headers' || k == 'extra')) {
      values[k] = jsonEncode(v);
    } else if (v is String || v is int || v is bool) {
      values[k] = v.toString();
    } else {
      throw _unsupported;
    }
  }
  if (!const {null, '2'}.contains(values.remove('v'))) throw _unsupported;
  final host = (values.remove('add') ?? '').toLowerCase();
  final id = values.remove('id')?.toLowerCase() ?? '';
  final port = int.parse(values.remove('port') ?? '');
  _checkEndpoint(host, port);
  if (!_uuid.hasMatch(id)) throw _invalid;
  final ps = values.remove('ps');
  final rawName = (label ?? (hash < 0 ? ps : Uri.decodeComponent(payload.substring(hash + 1))) ?? '').trim();
  final name = _checkName(rawName.isEmpty ? host : rawName);
  values.removeWhere((_, v) => v.isEmpty);
  final aid = int.parse(values.remove('aid') ?? '0');
  if (aid < 0 || aid > 65535) throw _invalid;
  final method = values.remove('scy') ?? 'auto';
  if (!const {'auto', 'none', 'zero', 'aes-128-gcm', 'chacha20-poly1305'}.contains(method)) throw _unsupported;
  final type = values.remove('type');
  final network = values.remove('net') ?? 'tcp';
  if (type != null && type != 'none' && type != network && !(network == 'grpc' && type == 'gun')) {
    if (network != 'tcp' || type != 'http') throw _unsupported;
    values['headertype'] = 'http';
  }
  values['type'] = network;
  final tls = values.remove('tls');
  if (tls != null) {
    if (values.containsKey('security') && values['security'] != tls) throw _invalid;
    values['security'] = tls;
  }
  _transport(values, 'vmess');
  final settings = <String, dynamic>{
    'v': '2',
    'add': host,
    'port': port,
    'id': id,
    'aid': aid,
    'scy': method,
    'net': values.remove('type') ?? 'tcp',
    'tls': values['security'] ?? '',
    ...values,
  };
  final core = 'vmess://${base64Encode(utf8.encode(jsonEncode({...settings, 'ps': name})))}';
  return PersonalServer._(name, 'vmess', host, port, core, core, jsonEncode(settings));
}

Map<String, String> _httpHeaders(_Json headers, {bool allowHost = false}) {
  final result = SplayTreeMap<String, String>();
  final seen = <String>{};
  for (final e in headers.entries) {
    final lower = e.key.toLowerCase();
    final value = e.value;
    if (!seen.add(lower) || (!allowHost && lower == 'host') || !RegExp(r"^[!#\$%&'*+.^_|~0-9a-z-]+$").hasMatch(lower)) {
      throw _unsupported;
    }
    final single = value is List && value.length == 1 ? value.single : value;
    if (single is! String) throw _unsupported;
    _checkFields(single);
    result[e.key] = single;
  }
  return result;
}

const _xhttpBase = {
  'host',
  'path',
  'headers',
  'domainStrategy',
  'xPaddingBytes',
  'xPaddingObfsMode',
  'xPaddingKey',
  'xPaddingHeader',
  'xPaddingPlacement',
  'xPaddingMethod',
  'sessionIDPlacement',
  'sessionIDKey',
  'seqPlacement',
  'seqKey',
  'uplinkHTTPMethod',
  'uplinkDataPlacement',
  'uplinkDataKey',
  'uplinkChunkSize',
  'noGRPCHeader',
  'noSSEHeader',
  'scMaxEachPostBytes',
  'scMinPostsIntervalMs',
  'scMaxBufferedPosts',
  'scStreamUpServerSecs',
  'xmux',
};

void _checkDownload(_Json dl) {
  _only(dl, {
    ..._xhttpBase,
    'address',
    'port',
    'security',
    'network',
    'tlsSettings',
    'realitySettings',
    'xhttpSettings',
    'splithttpSettings',
  });
  _checkEndpoint(dl['address'] as String, dl['port'] as int);
  final network = dl['network'];
  if (network != null && !_xhttpTypes.contains(network)) throw _unsupported;
  if (dl['xhttpSettings'] != null && dl['splithttpSettings'] != null) throw _invalid;
  final nested = dl['xhttpSettings'] ?? dl['splithttpSettings'];
  if (nested != null) {
    final settings = _object(nested);
    _only(settings, {..._xhttpBase, 'extra', 'mode'});
    if (settings.containsKey('extra')) _only(_object(settings['extra']), _xhttpBase);
  }
  final security = dl['security'];
  final tls = dl['tlsSettings'];
  final reality = dl['realitySettings'];
  if (!const {null, 'none', 'tls', 'reality'}.contains(security) ||
      (security == 'tls') != (tls != null) ||
      (security == 'reality') != (reality != null)) {
    throw _unsupported;
  }
  if (tls != null) _only(_object(tls), {'serverName', 'allowInsecure', 'alpn', 'fingerprint'});
  if (reality != null) _only(_object(reality), {'serverName', 'publicKey', 'shortId', 'fingerprint'});
}

// Sing-box uses server/server_port and a nested tls block. Translate those
// fields explicitly or reject the document before asking the core to parse it.
_Json _singBoxDownload(_Json download) {
  if (!download.containsKey('server') && !download.containsKey('server_port') && !download.containsKey('tls')) {
    return download;
  }
  _only(download, {..._xhttpBase, 'server', 'server_port', 'tls'});
  final tls = _object(download['tls'] ?? <String, dynamic>{});
  _only(tls, {'enabled', 'server_name', 'insecure', 'alpn', 'utls', 'reality'});
  final utls = _object(tls['utls'] ?? <String, dynamic>{});
  _only(utls, {'enabled', 'fingerprint'});
  final reality = _object(tls['reality'] ?? <String, dynamic>{});
  _only(reality, {'enabled', 'public_key', 'short_id'});
  if ((tls.isNotEmpty && tls['enabled'] != true) ||
      (reality.isNotEmpty && (reality['enabled'] != true || tls['insecure'] != null || tls['alpn'] != null))) {
    throw _unsupported;
  }
  return {
    for (final e in download.entries)
      if (_xhttpBase.contains(e.key)) e.key: e.value,
    if (download['server'] != null) 'address': download['server'],
    if (download['server_port'] != null) 'port': download['server_port'],
    if (tls.isNotEmpty) ...{
      'security': reality.isEmpty ? 'tls' : 'reality',
      (reality.isEmpty ? 'tlsSettings' : 'realitySettings'): {
        if (tls['server_name'] != null) 'serverName': tls['server_name'],
        if (tls['insecure'] != null) 'allowInsecure': tls['insecure'],
        if (tls['alpn'] != null) 'alpn': tls['alpn'] is String ? [tls['alpn']] : tls['alpn'],
        if (utls['enabled'] == true) 'fingerprint': utls['fingerprint'],
        if (reality.isNotEmpty) ...{'publicKey': reality['public_key'], 'shortId': reality['short_id'] ?? ''},
      },
    },
  };
}
