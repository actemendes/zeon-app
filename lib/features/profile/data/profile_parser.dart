import 'dart:convert';
import 'dart:io';

import 'package:dartx/dartx.dart';
import 'package:dio/dio.dart';
import 'package:fpdart/fpdart.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:meta/meta.dart';
import 'package:zeon/core/db/db.dart';
import 'package:zeon/core/http_client/dio_http_client.dart';
import 'package:zeon/features/profile/data/profile_data_mapper.dart';
import 'package:zeon/features/profile/data/profile_name_parser.dart';
import 'package:zeon/features/profile/data/subscription_url_policy.dart';
import 'package:zeon/features/profile/model/profile_entity.dart';
import 'package:zeon/features/profile/model/profile_failure.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';
import 'package:zeon/singbox/model/singbox_proxy_type.dart';
import 'package:zeon/utils/utils.dart';

/// parse profile subscription url and headers for data
///
/// ***name parser hierarchy:***
/// - UserOverride.name
/// - `profile-title` header
/// - `content-disposition` header
/// - url fragment (example: `https://example.com/config#user`) -> name=`user`
/// - url filename extension (example: `https://example.com/config.json`) -> name=`config`
/// - if none of these methods return a non-blank string, switch(profileType)
/// - remote:  fallback to `Remote Profile`
/// - local: fallback to protocol, extracted from content by protocol()

class ProfileParser {
  static const infiniteTrafficThreshold = 920_233_720_368;
  static const infiniteTimeThreshold = 92_233_720_368;
  static const allowedOverrideConfigs = [
    'connection-test-url',
    'direct-dns-address',
    'remote-dns-address',
    'warp',
    'warp2',
    'tls-tricks',
  ];
  static const allowedProfileHeaders = [
    'profile-title',
    'content-disposition',
    'subscription-userinfo',
    'profile-update-interval',
    'support-url',
    'profile-web-page-url',
    'enable-warp',
    'enable-fragment',
    'ok24-status',
    'ok24-expires-at',
  ];

  @visibleForTesting
  static String? publicFallbackUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !_controlPlaneProfileHosts.contains(uri.host.toLowerCase())) return null;
    final segments = uri.pathSegments;
    if (segments.length == 2 && segments.first == "open" && segments.last.isNotEmpty) {
      return Uri(
        scheme: "https",
        host: "zeon-vps.link",
        pathSegments: segments,
        query: uri.hasQuery ? uri.query : null,
        fragment: uri.hasFragment ? uri.fragment : null,
      ).toString();
    }
    if (segments.length == 2 && segments.first == "subscription" && segments.last.isNotEmpty) {
      return Uri(
        scheme: "https",
        host: "ok24-server.com",
        pathSegments: [".netlify", "functions", "subscription", segments.last],
        query: uri.hasQuery ? uri.query : null,
        fragment: uri.hasFragment ? uri.fragment : null,
      ).toString();
    }
    return null;
  }

  // The IP remains accepted only for profiles persisted by pre-domain clients.
  // New control-plane requests use the publicly trusted domain.
  static const _controlPlaneProfileHosts = <String>{"api.zeon-vps.online", "130.49.151.173"};

  final Ref _ref;
  final DioHttpClient _httpClient;

  ProfileParser({required Ref ref, required DioHttpClient httpClient}) : _ref = ref, _httpClient = httpClient;
  TaskEither<ProfileFailure, ProfileEntriesCompanion> addLocal({
    required String id,
    required String content,
    required String tempFilePath,
    required UserOverride? userOverride,
  }) {
    return TaskEither.tryCatch(() async {
          await expandRemoteLinesInParallel(
            tempFilePath: tempFilePath,
            httpClient: _httpClient,
            cancelToken: CancelToken(),
            ref: _ref,
          );
          _prepareTempFileForCoreImport(tempFilePath);
        }, (error, stackTrace) => const ProfileFailure.unexpected())
        .flatMap((_) => TaskEither.fromEither(populateHeaders(content: content)))
        .flatMap(
          (populatedHeaders) => TaskEither.fromEither(
            parse(
              tempFilePath: tempFilePath,
              profile: ProfileEntity.local(
                id: id,
                active: true,
                name: '',
                lastUpdate: DateTime.now(),
                userOverride: userOverride,
                populatedHeaders: populatedHeaders,
              ),
            ).flatMap((profEntity) => Either.tryCatch(() => profEntity.toInsertEntry(), ProfileFailure.unexpected)),
          ),
        );
  }

  TaskEither<ProfileFailure, ProfileEntriesCompanion> addRemote({
    required String id,
    required String url,
    required String tempFilePath,
    required UserOverride? userOverride,
    CancelToken? cancelToken,
    bool proxyOnly = false,
    bool directOnly = false,
    bool disableRetry = false,
  }) =>
      _downloadProfile(
        canonicalizeZeonProfileUrl(url),
        tempFilePath,
        cancelToken,
        proxyOnly: proxyOnly,
        directOnly: directOnly,
        disableRetry: disableRetry,
      ).flatMap(
        (remoteHeaders) =>
            TaskEither.fromEither(
              populateHeaders(content: File(tempFilePath).readAsStringSync(), remoteHeaders: remoteHeaders),
            ).flatMap(
              (populatedHeaders) => TaskEither.fromEither(
                parse(
                  tempFilePath: tempFilePath,
                  profile: ProfileEntity.remote(
                    id: id,
                    active: true,
                    name: '',
                    url: canonicalizeZeonProfileUrl(url),
                    lastUpdate: DateTime.now(),
                    userOverride: userOverride,
                    populatedHeaders: populatedHeaders,
                  ),
                ).flatMap((profEntity) => Either.tryCatch(() => profEntity.toInsertEntry(), ProfileFailure.unexpected)),
              ),
            ),
      );

  TaskEither<ProfileFailure, ProfileEntriesCompanion> updateRemote({
    required RemoteProfileEntity rp,
    required String tempFilePath,
    CancelToken? cancelToken,
    bool proxyOnly = false,
    bool directOnly = false,
    bool disableRetry = false,
  }) =>
      _downloadProfile(
        canonicalizeZeonProfileUrl(rp.url),
        tempFilePath,
        cancelToken,
        proxyOnly: proxyOnly,
        directOnly: directOnly,
        disableRetry: disableRetry,
      ).flatMap(
        (remoteHeaders) =>
            TaskEither.fromEither(
              populateHeaders(content: File(tempFilePath).readAsStringSync(), remoteHeaders: remoteHeaders),
            ).flatMap(
              (populatedHeaders) => TaskEither.fromEither(
                parse(
                  tempFilePath: tempFilePath,
                  profile: rp.copyWith(url: canonicalizeZeonProfileUrl(rp.url), populatedHeaders: populatedHeaders),
                ).flatMap((profEntity) => Either.tryCatch(() => profEntity.toUpdateEntry(), ProfileFailure.unexpected)),
              ),
            ),
      );

  Either<ProfileFailure, ProfileEntriesCompanion> offlineUpdate({
    required ProfileEntity profile,
    required String tempFilePath,
  }) {
    _prepareTempFileForCoreImport(tempFilePath);
    return profile
        .map(
          remote: (rp) => parse(profile: rp, tempFilePath: tempFilePath),
          local: (lp) => parse(tempFilePath: tempFilePath, profile: lp),
        )
        .flatMap((profEntity) => Either.tryCatch(() => profEntity.toUpdateEntry(), ProfileFailure.unexpected));
  }

  TaskEither<ProfileFailure, Map<String, dynamic>> _downloadProfile(
    String url,
    String tempFilePath,
    CancelToken? cancelToken, {
    bool proxyOnly = false,
    bool directOnly = false,
    bool disableRetry = false,
  }) => TaskEither.tryCatch(() async {
    // if (url.startsWith("http://"))
    //   throw const ProfileFailure.invalidUrl('HTTP is not supported. Please use HTTPS for secure connection.');

    Future<Response> download(String targetUrl) => _httpClient.download(
      enforceZeonSingBoxSubscriptionUrl(targetUrl),
      tempFilePath,
      cancelToken: cancelToken,
      userAgent: _ref.read(ConfigOptions.useXrayCoreWhenPossible)
          ? _httpClient.userAgent.replaceAll("ZEON", "ZEONX")
          : null,
      proxyOnly: proxyOnly,
      directOnly: directOnly,
      disableRetry: disableRetry,
    );

    late final Response rs;
    try {
      try {
        rs = await download(url.trim());
      } on DioException catch (error) {
        final fallbackUrl = proxyOnly && _isTransportFailure(error) ? publicFallbackUrl(url) : null;
        if (fallbackUrl == null) rethrow;
        rs = await download(fallbackUrl);
      }
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) {
        throw const ProfileFailure.cancelByUser('HTTP request for getting profile content canceled by user.');
      }
      rethrow;
    }
    await expandRemoteLinesInParallel(
      tempFilePath: tempFilePath,
      httpClient: _httpClient,
      cancelToken: cancelToken ?? CancelToken(),
      ref: _ref,
      proxyOnly: proxyOnly,
      directOnly: directOnly,
      disableRetry: disableRetry,
    );
    final rawContent = File(tempFilePath).readAsStringSync();
    final ok24MetaHeaders = _extractOk24MetaHeaders(rawContent);
    _prepareTempFileForCoreImport(tempFilePath);
    // fixing headers before return
    final responseHeaders = rs.headers.map.map((key, value) {
      if (value.length == 1) return MapEntry(key, value.first);
      return MapEntry(key, value);
    });
    for (final entry in ok24MetaHeaders.entries) {
      // Keep canonical name headers from transport when present.
      if (entry.key == "profile-title") {
        final existing = responseHeaders["profile-title"]?.toString().trim() ?? "";
        if (existing.isNotEmpty) continue;
      }
      responseHeaders[entry.key] = entry.value;
    }
    return responseHeaders;
  }, (err, st) => err is ProfileFailure ? err : ProfileFailure.unexpected(err, st));

  static bool _isTransportFailure(DioException error) =>
      error.type == DioExceptionType.connectionError ||
      error.type == DioExceptionType.connectionTimeout ||
      error.type == DioExceptionType.receiveTimeout ||
      error.type == DioExceptionType.unknown && error.error is SocketException;

  static Map<String, String> _extractOk24MetaHeaders(String content) {
    try {
      final decodedContent = _decodeOuterBase64Json(content);
      final decoded = jsonDecode(decodedContent);
      final decodedMap = _asMap(decoded);
      if (decodedMap != null) {
        return _extractOk24MetaHeadersFromMap(decodedMap);
      }
    } catch (_) {
      // Fallback for line-by-line payloads.
    }

    final lines = _decodeOuterBase64Json(content).split('\n');
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || !trimmed.startsWith('{')) continue;
      try {
        final map = _asMap(jsonDecode(trimmed));
        if (map == null) continue;
        final headers = _extractOk24MetaHeadersFromMap(map);
        if (headers.isNotEmpty) {
          return headers;
        }
      } catch (_) {
        // Ignore malformed lines.
      }
    }
    return const {};
  }

  static Map<String, String> _extractOk24MetaHeadersFromMap(Map<String, dynamic> decoded) {
    final ok24Map = _asMap(decoded["ok24_meta"]) ?? const <String, dynamic>{};
    final profileMap = _asMap(decoded["profile"]) ?? const <String, dynamic>{};

    final login = _firstNonEmpty([
      _decodeMaybeBase64Token(ok24Map["login"]),
      _decodeMaybeBase64Token(decoded["login"]),
      _decodeMaybeBase64Token(profileMap["login"]),
    ]);
    final status = _firstNonEmpty([
      _decodeMaybeBase64Token(ok24Map["status"]),
      _decodeMaybeBase64Token(decoded["status"]),
      _decodeMaybeBase64Token(profileMap["status"]),
    ]);
    final expiresAt = _firstNonEmpty([
      _decodeMaybeBase64Token(ok24Map["expires_at"]),
      _decodeMaybeBase64Token(decoded["expires_at"]),
      _decodeMaybeBase64Token(profileMap["expires_at"]),
      _decodeMaybeBase64Token(profileMap["expiresAt"]),
    ]);

    final headers = <String, String>{};
    if (login != null && login.isNotEmpty) {
      headers["profile-title"] = login;
    }
    if (status != null && status.isNotEmpty) {
      headers["ok24-status"] = status.toLowerCase();
    }
    if (expiresAt != null && expiresAt.isNotEmpty) {
      headers["ok24-expires-at"] = expiresAt;
    }

    final parsedExpire = expiresAt == null ? null : _parseFlexibleExpire(expiresAt);
    if (parsedExpire != null) {
      final now = DateTime.now().toUtc();
      final normalizedStatus = (status ?? "").toLowerCase();
      final effectiveExpire = normalizedStatus == "inactive" && parsedExpire.isAfter(now)
          ? now.subtract(const Duration(seconds: 1))
          : parsedExpire;
      final expireSeconds = (effectiveExpire.millisecondsSinceEpoch / 1000).floor();
      headers["subscription-userinfo"] =
          "upload=0; download=0; total=${infiniteTrafficThreshold + 1}; expire=$expireSeconds";
    }

    final profileWebPageUrl =
        decoded["profile-web-page-url"]?.toString() ??
        decoded["profileWebPageUrl"]?.toString() ??
        decoded["openUrl"]?.toString();
    if (profileWebPageUrl != null && profileWebPageUrl.isNotEmpty && isUrl(profileWebPageUrl)) {
      headers["profile-web-page-url"] = profileWebPageUrl;
    }

    final supportUrl =
        decoded["support-url"]?.toString() ??
        decoded["supportUrl"]?.toString() ??
        decoded["siteFaqTroubleshootingUrl"]?.toString();
    if (supportUrl != null && supportUrl.isNotEmpty && isUrl(supportUrl)) {
      headers["support-url"] = supportUrl;
    }

    return headers;
  }

  static String _normalizeContentForCoreImport(String content, {bool strictTransport = false}) {
    final normalized = _decodeOuterBase64Json(content).trim();
    if (normalized.isEmpty) return content;
    final converted = _convertXrayJsonLinesToUriList(normalized, strictTransport: strictTransport);
    return sanitizeImportedServerConfigs(converted ?? normalized);
  }

  static String normalizeContentForCoreImport(String content, {bool strictTransport = false}) =>
      _normalizeContentForCoreImport(content, strictTransport: strictTransport);

  @visibleForTesting
  static String sanitizeImportedServerConfigs(String content) {
    final filteredLines = content.split('\n').where((line) => !_isAutoServerConfigLine(line.trim())).join('\n').trim();
    if (filteredLines.isEmpty) return filteredLines;

    try {
      final decoded = jsonDecode(filteredLines);
      if (_isAutoServerConfigMap(_asMap(decoded))) {
        return '';
      }
      return jsonEncode(_removeAutoServerConfigsFromJson(decoded));
    } catch (_) {
      return filteredLines;
    }
  }

  static bool _isAutoServerConfigLine(String line) {
    if (line.isEmpty) return false;
    if (_isUriLine(line)) {
      final uri = Uri.tryParse(line);
      if (uri != null && uri.hasFragment) {
        final name = _decodeServerFragment(uri.fragment);
        return name == null || _isAutoServerConfigName(name);
      }
    }
    if (!line.startsWith('{')) return false;
    try {
      return _isAutoServerConfigMap(_asMap(jsonDecode(line)));
    } catch (_) {
      return false;
    }
  }

  static String? _decodeServerFragment(String fragment) {
    try {
      return Uri.decodeComponent(fragment);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static bool _isAutoServerConfigMap(Map<String, dynamic>? value) {
    if (value == null) return false;
    return _isAutoServerConfigName(_stringValue(value["remarks"])) ||
        _isAutoServerConfigName(_stringValue(value["tag"]));
  }

  static bool _isAutoServerConfigName(String? value) {
    if (value == null) return false;
    return RegExp(r"\u0430\u0432\u0442\u043e\s*\|", caseSensitive: false).hasMatch(value);
  }

  static dynamic _removeAutoServerConfigsFromJson(dynamic value) {
    if (value is List) {
      return value
          .where((item) {
            if (item is String) return !_isAutoServerConfigName(item);
            return !_isAutoServerConfigMap(_asMap(item));
          })
          .map(_removeAutoServerConfigsFromJson)
          .toList();
    }
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        final sanitized = _removeAutoServerConfigsFromJson(entry.value);
        if (key == "default" && sanitized is String && _isAutoServerConfigName(sanitized)) {
          continue;
        }
        out[key] = sanitized;
      }
      return out;
    }
    return value;
  }

  static void _prepareTempFileForCoreImport(String tempFilePath) {
    final file = File(tempFilePath);
    final rawContent = file.readAsStringSync();
    final normalizedForCore = _normalizeContentForCoreImport(rawContent);
    if (normalizedForCore != rawContent) {
      file.writeAsStringSync(normalizedForCore);
    }
    _sanitizeUnsupportedConfigFields(tempFilePath);
  }

  // Convert only proxy leaves. Never import another client's listeners, DNS,
  // routing, executable settings or synthetic balancer into the running TUN.
  static String? _convertXrayJsonLinesToUriList(String content, {required bool strictTransport}) {
    final output = <String>[];
    final grouped = <String, String>{};
    var converted = false;

    String? finish() {
      // Some providers include a synthetic "Auto" profile with a copy of
      // every leaf. Prefer the named individual profiles, but keep unique
      // members of a standalone balancer for ZEON's own Auto selector.
      final known = output.map((link) => link.split('#').first).toSet();
      for (final entry in grouped.entries) {
        if (!known.contains(entry.key)) output.add(entry.value);
      }
      return converted ? output.join('\n') : null;
    }

    void append(dynamic value) {
      if (value is List) {
        for (final item in value) {
          append(item);
        }
        return;
      }
      if (value is String) {
        final link = value.trim();
        if (_isUriLine(link) &&
            !link.contains(RegExp(r'[\r\n]')) &&
            !link.startsWith('direct://') &&
            !link.startsWith('xdirect://')) {
          output.add(link);
          converted = true;
        }
        return;
      }
      final root = _asMap(value);
      if (root == null) return;
      if (root["outbounds"] == null && root["protocol"] == null) {
        for (final key in ["items", "configs", "data", "servers"]) {
          final entries = root[key];
          if (entries is List || (key == "data" && entries is Map)) {
            append(entries);
            break;
          }
        }
        return;
      }
      final outbounds = root["outbounds"] == null ? [root] : _asList(root["outbounds"]);
      final balanced = _asList(_asMap(root["routing"])?["balancers"]).isNotEmpty;
      for (final item in outbounds) {
        final outbound = _asMap(item);
        if (outbound == null || outbound["protocol"] == null || outbound["type"] != null) continue;
        // An unsupported Xray-only document must not fall through to the
        // native sing-box parser after all of its leaves were rejected.
        converted = true;
        final name =
            (balanced ? _stringValue(outbound["tag"]) : null) ??
            _stringValue(root["remarks"]) ??
            _stringValue(root["name"]) ??
            _stringValue(outbound["tag"]) ??
            "proxy";
        if (_isAutoServerConfigName(name)) continue;
        try {
          if (strictTransport && !_canRepresentStream(outbound)) continue;
          for (final link in _xrayProxyLinks(outbound, name)) {
            if (balanced) {
              grouped[link.split('#').first] = link;
            } else {
              output.add(link);
            }
          }
        } on FormatException {
          // A malformed peer must not discard the remainder of a subscription.
        } on ArgumentError {
          continue;
        }
      }
    }

    // Decode the entire document first. Splitting a formatted array by newline
    // can silently discard every profile except its last object.
    if (content.startsWith('{') || content.startsWith('[')) {
      try {
        append(jsonDecode(content));
        return finish();
      } on FormatException {
        // Providers also emit NDJSON mixed with ordinary proxy links.
      }
    }
    for (final rawLine in const LineSplitter().convert(content)) {
      final line = rawLine.trim();
      if (_isUriLine(line)) {
        output.add(line);
      } else if (line.startsWith('{') || line.startsWith('[')) {
        try {
          append(jsonDecode(line));
        } on FormatException {
          continue;
        }
      }
    }
    return finish();
  }

  static bool _isUriLine(String line) {
    return RegExp('^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(line);
  }

  // Never discard unsupported trust settings. Only VLESS TLS and Hysteria2
  // can carry a single whole-certificate SHA-256 pin through the URI bridge.
  static bool _supportedXraySecurity(dynamic value, {bool download = false, bool allowCertPin = false}) {
    if (value == null) return true;
    final stream = _asMap(value);
    if (stream == null) return false;
    final security = _stringValue(stream["security"])?.toLowerCase() ?? "none";
    if (security != "none" && security != "tls" && security != "reality") return false;
    if (download && security != "none" && stream["security"] != security) return false;
    final tls = _asMap(stream["tlsSettings"]);
    final reality = _asMap(stream["realitySettings"]);
    if (stream["tlsSettings"] != null && tls == null) return false;
    if (stream["realitySettings"] != null && reality == null) return false;
    if (download && security == "none" && (tls != null || reality != null)) return false;
    for (final settings in [tls, reality]) {
      if (settings == null) continue;
      if (_boolValue(settings["disableSystemRoot"]) == true) return false;
      for (final entry in settings.entries) {
        final key = entry.key.toLowerCase().replaceAll('_', '');
        final data = entry.value;
        if (key.startsWith('pinnedpeer') || key == 'pinsha256') {
          if (!allowCertPin ||
              download ||
              security != 'tls' ||
              !identical(settings, tls) ||
              entry.key != 'pinnedPeerCertSha256' ||
              data is! String ||
              !RegExp(r'^(?:[0-9a-fA-F]{64}|[0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){31})$').hasMatch(data)) {
            return false;
          }
          continue;
        }
        if (data == null || data == '' || (data is List && data.isEmpty)) continue;
        if (key.startsWith('certificate') ||
            key.startsWith('verifypeercert') ||
            key == 'servernametoverify' ||
            key == 'mldsa65verify') {
          return false;
        }
      }
    }
    if (security != "reality") return !download || security != "tls" || tls != null;
    if (reality == null) return false;
    // ray2sing parses downloadSettings directly, without the URI aliases.
    final key = reality["publicKey"] ?? (download ? null : reality["password"] ?? reality["public_key"]);
    final sid = reality["shortId"] ?? reality["short_id"] ?? "";
    if (download && (_stringValue(reality["fingerprint"]) == null || reality["short_id"] != null)) return false;
    if (key is! String || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(key)) return false;
    if (sid is! String || !RegExp(r'^(?:[0-9a-fA-F]{2}){0,8}$').hasMatch(sid)) return false;
    final bytes = base64Url.decode('$key=');
    return bytes.length == 32 && bytes.any((byte) => byte != 0);
  }

  static String? _xrayHost(dynamic value) {
    if (value is! String) return null;
    final host = value.trim();
    if (host.isEmpty || host.contains(RegExp(r'[\s/?#@]'))) return null;
    try {
      // Validate IPv6 before a bad host can terminate the peer iterator.
      return Uri(host: host).host.isEmpty ? null : host;
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static Iterable<String> _xrayProxyLinks(Map<String, dynamic> outbound, String remarks) sync* {
    final protocol = _stringValue(outbound["protocol"])?.toLowerCase();
    final settings = _asMap(outbound["settings"]);
    if (protocol == null || settings == null) return;
    final supportsPin =
        protocol == 'vless' ||
        protocol == 'hysteria2' ||
        protocol == 'hy2' ||
        (protocol == 'hysteria' && _intValue(settings['version']) == 2);
    if (!_supportedXraySecurity(outbound["streamSettings"], allowCertPin: supportsPin)) return;
    final stream = _asMap(outbound["streamSettings"]);
    final sockopt = _asMap(stream?["sockopt"]);
    // Flattening a chain would send traffic to a different first hop.
    if (_stringValue(_asMap(outbound["proxySettings"])?["tag"]) != null ||
        _stringValue(sockopt?["dialerProxy"]) != null) {
      return;
    }
    if (protocol == "hysteria" || protocol == "hysteria2" || protocol == "hy2") {
      if (_stringValue(stream?["security"])?.toLowerCase() == "reality") return;
      final link = _buildHysteriaUri(outbound, remarks, protocol: protocol);
      if (link != null) yield link;
      return;
    }
    if (protocol == "shadowsocks") {
      // Plain TCP only. Never silently drop a tunnel, plugin or TLS layer.
      final network = _stringValue(stream?["network"])?.toLowerCase() ?? "tcp";
      if (!const {"tcp", "raw"}.contains(network) ||
          (_stringValue(stream?["security"]) ?? "none") != "none" ||
          stream?["tcpSettings"] != null ||
          stream?["rawSettings"] != null ||
          settings["plugin"] != null ||
          settings["uot"] == true) {
        return;
      }
      for (final peer in _asList(settings["servers"] ?? [settings])) {
        final server = _asMap(peer);
        final host = _xrayHost(server?["address"]);
        final port = _intValue(server?["port"]);
        final method = _stringValue(server?["method"]);
        final password = server?["password"];
        if (host == null ||
            port == null ||
            port < 1 ||
            port > 65535 ||
            method == null ||
            password is! String ||
            password.isEmpty ||
            server?["plugin"] != null ||
            server?["uot"] == true) {
          continue;
        }
        yield Uri(
          scheme: "ss",
          userInfo: '${Uri.encodeComponent(method)}:${Uri.encodeComponent(password)}',
          host: host,
          port: port,
          fragment: remarks,
        ).toString();
      }
      return;
    }
    if (protocol != "vless" && protocol != "trojan" && protocol != "vmess") return;
    final params = _xrayTransportParams(outbound);
    final peers = settings[protocol == "trojan" ? "servers" : "vnext"] ?? [settings];
    for (final peer in _asList(peers)) {
      final server = _asMap(peer);
      final host = _xrayHost(server?["address"]);
      final port = _intValue(server?["port"]);
      if (server == null || host == null || port == null || port < 1 || port > 65535) continue;
      if (protocol == "trojan") {
        final password = server["password"];
        if (password is! String || password.isEmpty) continue;
        yield Uri(
          scheme: protocol,
          userInfo: Uri.encodeComponent(password),
          host: host,
          port: port,
          queryParameters: params.isEmpty ? null : params,
          fragment: remarks,
        ).toString();
        continue;
      }
      for (final entry in _asList(server["users"] ?? [server])) {
        final user = _asMap(entry);
        final id = _stringValue(user?["id"]);
        if (user == null || id == null) continue;
        if (protocol == "vmess") {
          final body = jsonEncode({
            ...params,
            "v": "2",
            "ps": remarks,
            "add": host,
            "port": port,
            "id": id,
            "aid": user["alterId"] ?? 0,
            "scy": user["security"] ?? "auto",
            "net": params["type"] ?? "tcp",
            "tls": params["security"] ?? "",
            if (params["serviceName"] != null) "path": params["serviceName"],
          });
          yield "vmess://${base64Encode(utf8.encode(body))}";
          continue;
        }
        final flow = _stringValue(user["flow"]) ?? _stringValue(settings["flow"]);
        final packet = _stringValue(user["packetEncoding"] ?? user["packet_encoding"] ?? settings["packetEncoding"]);
        final encryption = _stringValue(user["encryption"]);
        if (encryption != null && encryption.toLowerCase() != "none") continue;
        yield Uri(
          scheme: protocol,
          userInfo: Uri.encodeComponent(id),
          host: host,
          port: port,
          fragment: remarks,
          queryParameters: {...params, if (flow != null) "flow": flow, if (packet != null) "packetEncoding": packet},
        ).toString();
      }
    }
  }

  static String? _buildHysteriaUri(Map<String, dynamic> outbound, String remarks, {required String protocol}) {
    final settings = _asMap(outbound["settings"]);
    final host = _xrayHost(settings?["address"]);
    final port = _intValue(settings?["port"]);
    if (host == null || port == null || port < 1 || port > 65535) return null;

    final stream = _asMap(outbound["streamSettings"]);
    final tls = _asMap(stream?["tlsSettings"]);
    final hysteria = _asMap(stream?["hysteriaSettings"]);

    final auth = hysteria?["auth"] as String?;
    final pin = tls?["pinnedPeerCertSha256"] as String?;
    final insecure = _boolValue(tls?["allowInsecure"]);
    final sni = _stringValue(tls?["serverName"]);
    final version = _intValue(settings?["version"]);

    final useHy2 = protocol == "hysteria2" || protocol == "hy2" || version == 2;
    if (useHy2) {
      // sing-box supports one Salamander layer. A partial conversion of
      // a UDP chain would leave the server unable to decode the datagrams.
      final mask = _asMap(stream?["finalmask"]);
      final udp = mask?["udp"];
      if (udp != null && udp is! List) return null;
      final layers = _asList(udp);
      String? salamander;
      if (layers.isNotEmpty) {
        if (layers.length != 1) return null;
        final layer = _asMap(layers.single);
        if (layer?["type"] != "salamander") return null;
        final password = _asMap(layer?["settings"])?["password"];
        if (password is! String || password.isEmpty) return null;
        salamander = password;
      }
      final uri = Uri(
        scheme: "hy2",
        userInfo: Uri.encodeComponent(auth ?? ""),
        host: host,
        port: port,
        queryParameters: <String, String>{
          if (sni != null && sni.isNotEmpty) "sni": sni,
          if (salamander != null) ...{"obfs": "salamander", "obfs-password": salamander},
          if (pin != null) "pinSHA256": pin else if (insecure == true) "insecure": "1",
        },
        fragment: remarks,
      );
      return uri.toString();
    }

    final uri = Uri(
      scheme: "hysteria",
      host: host,
      port: port,
      queryParameters: <String, String>{
        if (auth != null && auth.isNotEmpty) "auth": auth,
        if (sni != null && sni.isNotEmpty) "peer": sni,
        if (insecure == true) "insecure": "1",
      },
      fragment: remarks,
    );
    return uri.toString();
  }

  // Only a single TLS ClientHello layer can be represented here. Never
  // flatten a chain or apply a different setting to REALITY.
  static String? _helloFragment(Map<String, dynamic> stream) {
    final layers = _asMap(stream['finalmask'])?['tcp'];
    if (layers is! List || layers.length != 1) return null;
    final layer = _asMap(layers.single);
    final config = _asMap(layer?['settings']);
    if (layer?['type'] != 'fragment' || config == null || config['packets'] != 'tlshello') return null;
    String? range(String key, int min, int max) {
      final values = config['${key}s'];
      if (values != null && (values is! List || values.length != 1)) return null;
      final field = values is List ? values.single : config[key];
      if (field == null && key == 'delay') return '0';
      if (field is! String && field is! int) return null;
      final text = field.toString();
      if (!RegExp(r'^[0-9]{1,5}(-[0-9]{1,5})?$').hasMatch(text)) return null;
      final parts = text.split('-').map(int.parse);
      if (parts.first < min || parts.first > parts.last || parts.last > max) return null;
      return text;
    }

    final length = range('length', 1, 16384);
    final delay = range('delay', 0, 100);
    if (length == null || delay == null) return null;
    final limit = config['maxSplit']?.toString() ?? '';
    if (limit.isNotEmpty && limit != '0') {
      if (!RegExp(r'^[0-9]{1,5}$').hasMatch(limit) || int.parse(limit) < 2 || int.parse(limit) > 16384) return null;
      return '$length,$delay,$limit';
    }
    return '$length,$delay';
  }

  static const _xhttpFields = {
    'headers',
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
    'downloadSettings',
    'domainStrategy',
  };

  // Subscription feeds can include inert settings for many transports. For a
  // manually supplied leaf, never accept a different transport as a fallback.
  static bool _canRepresentStream(Map<String, dynamic> outbound) {
    final stream = _asMap(outbound['streamSettings']);
    if (stream == null) return outbound['streamSettings'] == null;
    final protocol = outbound['protocol'];
    final network = _stringValue(stream['network'])?.toLowerCase() ?? 'tcp';
    final security = _stringValue(stream['security'])?.toLowerCase() ?? 'none';
    bool active(dynamic value) =>
        value != null &&
        value != false &&
        value != '' &&
        !(value is List && value.isEmpty) &&
        !(value is Map && value.isEmpty);
    bool supports(String key, Set<String> fields) {
      final settings = _asMap(stream[key]);
      if (settings == null) return stream[key] == null;
      return settings.entries.every((e) => fields.contains(e.key) || !active(e.value));
    }

    final masks = _asMap(stream['finalmask']);
    if (masks == null && stream['finalmask'] != null) return false;
    if (masks != null && masks.entries.any((e) => e.key != 'udp' && e.key != 'tcp' && active(e.value))) return false;
    if (active(masks?['tcp']) &&
        (protocol != 'vless' ||
            security != 'tls' ||
            !const {'ws', 'grpc'}.contains(network) ||
            _helloFragment(stream) == null)) {
      return false;
    }
    final hy2 =
        protocol == 'hysteria2' ||
        protocol == 'hy2' ||
        (protocol == 'hysteria' && _intValue(_asMap(outbound['settings'])?['version']) == 2);
    if (active(masks?['udp']) && !hy2) return false;
    if (!supports('tlsSettings', {
      'serverName',
      'server_name',
      'allowInsecure',
      'pinnedPeerCertSha256',
      if (!hy2) ...['alpn', 'fingerprint'],
    })) {
      return false;
    }
    if (!supports('realitySettings', {
      'publicKey',
      'public_key',
      'password',
      'shortId',
      'short_id',
      'serverName',
      'server_name',
      'fingerprint',
    })) {
      return false;
    }
    if ((security != 'tls' && active(stream['tlsSettings'])) ||
        (security != 'reality' && active(stream['realitySettings']))) {
      return false;
    }
    if (hy2) {
      return const {'hysteria', 'hysteria2', 'hy2', 'udp', 'tcp'}.contains(network) &&
          supports('hysteriaSettings', {'auth', 'version'});
    }
    if (protocol == 'hysteria' || active(stream['sockopt'])) return false;
    for (final field in ['tcpSettings', 'rawSettings']) {
      if (!supports(field, {'header'})) return false;
      final header = _asMap(stream[field])?['header'];
      if (active(header) && (_asMap(header)?['type'] != 'none' || _asMap(header)!.length != 1)) return false;
    }
    for (final key in stream.keys) {
      if (!key.endsWith('Settings') || !active(stream[key])) continue;
      if (const {'tlsSettings', 'realitySettings', 'tcpSettings', 'rawSettings'}.contains(key)) continue;
      if (const {'xhttp', 'splithttp'}.contains(network) &&
          const {'xhttpSettings', 'splithttpSettings'}.contains(key)) {
        continue;
      }
      if (key != '${network}Settings') return false;
    }
    return switch (network) {
      'tcp' || 'raw' => true,
      'ws' || 'httpupgrade' => supports('${network}Settings', {'headers', 'host', 'path'}),
      'grpc' => supports('grpcSettings', {'authority', 'serviceName'}),
      'xhttp' || 'splithttp' =>
        !(stream['xhttpSettings'] != null && stream['splithttpSettings'] != null) &&
            supports(stream['xhttpSettings'] != null ? 'xhttpSettings' : 'splithttpSettings', {
              'host',
              'path',
              'mode',
              'extra',
              ..._xhttpFields,
            }),
      'http' || 'quic' => !active(stream['${network}Settings']),
      _ => false,
    };
  }

  static Map<String, String> _xrayTransportParams(Map<String, dynamic> outbound) {
    final params = <String, String>{};
    final stream = _asMap(outbound["streamSettings"]);
    if (stream == null) return params;

    final security = _stringValue(stream["security"])?.toLowerCase();
    if (security != null && security.isNotEmpty && security.toLowerCase() != "none") {
      params["security"] = security;
    }

    final network = _stringValue(stream["network"])?.toLowerCase();
    if (network != null && network.isNotEmpty && network != "tcp") {
      params["type"] = network;
    }
    if (outbound['protocol'] == 'vless' && security == 'tls' && (network == 'ws' || network == 'grpc')) {
      final fragment = _helloFragment(stream);
      if (fragment != null) params['xrayHello'] = fragment;
    }

    final tlsSettings = _asMap(stream["tlsSettings"]);
    final realitySettings = _asMap(stream["realitySettings"]);
    final sni =
        _stringValue(realitySettings?["serverName"] ?? realitySettings?["server_name"]) ??
        _stringValue(tlsSettings?["serverName"] ?? tlsSettings?["server_name"]);
    if (sni != null && sni.isNotEmpty) params["sni"] = sni;

    final fp = _stringValue(realitySettings?["fingerprint"]) ?? _stringValue(tlsSettings?["fingerprint"]);
    if (fp != null && fp.isNotEmpty) params["fp"] = fp;

    final allowInsecure = _boolValue(tlsSettings?["allowInsecure"]);
    final pin = tlsSettings?["pinnedPeerCertSha256"] as String?;
    if (pin != null) {
      params["pinnedPeerCertSha256"] = pin;
    } else if (allowInsecure == true) {
      params["allowInsecure"] = "1";
    }

    final alpnValue = tlsSettings?["alpn"];
    if (alpnValue is List) {
      final values = alpnValue.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
      if (values.isNotEmpty) params["alpn"] = values.join(",");
    } else if (alpnValue != null) {
      final alpn = alpnValue.toString().trim();
      if (alpn.isNotEmpty) params["alpn"] = alpn.replaceAll(' ', ',');
    }

    final pbk = _stringValue(
      realitySettings?["publicKey"] ?? realitySettings?["password"] ?? realitySettings?["public_key"],
    );
    if (pbk != null && pbk.isNotEmpty) params["pbk"] = pbk;
    final sid = _stringValue(realitySettings?["shortId"] ?? realitySettings?["short_id"]);
    if (sid != null && sid.isNotEmpty) params["sid"] = sid;

    final wsSettings = network == 'ws' || network == 'httpupgrade' ? _asMap(stream['${network}Settings']) : null;
    final wsHeaders = _asMap(wsSettings?["headers"]);
    if (wsSettings?['headers'] != null && wsHeaders == null) throw const FormatException('Invalid upgrade headers');
    var wsHost = _stringValue(wsSettings?["host"]);
    final headers = <String, String>{};
    for (final entry in wsHeaders?.entries ?? const <MapEntry<String, dynamic>>[]) {
      final value = entry.value;
      if (value is! String || value.contains(RegExp(r'[\r\n]'))) {
        throw const FormatException('Invalid upgrade header');
      }
      if (entry.key.toLowerCase() == 'host') {
        if (wsHost != null && wsHost != value) throw const FormatException('Conflicting upgrade host');
        wsHost = value;
      } else {
        headers[entry.key] = value;
      }
    }
    if (headers.isNotEmpty) params['headers'] = jsonEncode(headers);
    final wsPath = _stringValue(wsSettings?["path"]);
    if (wsHost != null && wsHost.isNotEmpty) params["host"] = wsHost;
    if (wsPath != null && wsPath.isNotEmpty) params["path"] = wsPath;

    final grpcSettings = network == 'grpc' ? _asMap(stream['grpcSettings']) : null;
    final authority = _stringValue(grpcSettings?["authority"]);
    if (authority != null && authority.isNotEmpty) params["authority"] = authority;
    final serviceName = _stringValue(grpcSettings?["serviceName"]);
    if (serviceName != null && serviceName.isNotEmpty) {
      params["serviceName"] = serviceName;
    }

    final xhttpSettings = network == 'xhttp' || network == 'splithttp'
        ? _asMap(stream["xhttpSettings"] ?? stream["splithttpSettings"])
        : null;
    final xhttpHost = _stringValue(xhttpSettings?["host"]);
    final xhttpPath = _stringValue(xhttpSettings?["path"]);
    final xhttpMode = _stringValue(xhttpSettings?["mode"]);
    if (xhttpHost != null && xhttpHost.isNotEmpty) params["host"] = xhttpHost;
    if (xhttpPath != null && xhttpPath.isNotEmpty) params["path"] = xhttpPath;
    if (xhttpMode != null && xhttpMode.isNotEmpty) params["mode"] = xhttpMode;

    if (xhttpSettings != null) {
      if (xhttpSettings["extra"] != null && xhttpSettings["extra"] is! Map) {
        throw const FormatException('Unsupported XHTTP extra settings');
      }
      final extra = {
        for (final key in _xhttpFields)
          if (xhttpSettings[key] != null) key: xhttpSettings[key],
        ...?_asMap(xhttpSettings["extra"]),
      };
      if (!_supportedXraySecurity(extra["downloadSettings"], download: true)) {
        throw const FormatException('Unsupported XHTTP download security');
      }
      if (extra.isNotEmpty) params["extra"] = jsonEncode(extra);
    }
    return params;
  }

  static String? _decodeMaybeBase64Token(dynamic value) {
    final raw = value?.toString();
    if (raw == null || raw.trim().isEmpty) return null;
    final v = raw.trim();
    final lower = v.toLowerCase();
    if (lower == "active" || lower == "inactive") return lower;
    if (v.contains("-") || v.contains(":") || v.contains("T") || v.contains(" ")) return v;
    final base64Like = RegExp(r'^[A-Za-z0-9+/_=-]+$').hasMatch(v);
    if (!base64Like) return v;
    return safeDecodeBase64(v).trim();
  }

  static String? _firstNonEmpty(List<String?> values) {
    for (final v in values) {
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  static Map<String, dynamic>? _asMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        out[entry.key.toString()] = entry.value;
      }
      return out;
    }
    return null;
  }

  static List<dynamic> _asList(dynamic value) {
    if (value is List) return value;
    return const [];
  }

  static String? _stringValue(dynamic value) {
    final str = value?.toString();
    if (str == null) return null;
    final trimmed = str.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static int? _intValue(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.isFinite && value == value.truncate() ? value.toInt() : null;
    return int.tryParse(value?.toString() ?? "");
  }

  static bool? _boolValue(dynamic value) {
    if (value is bool) return value;
    final raw = value?.toString().trim().toLowerCase();
    if (raw == null || raw.isEmpty) return null;
    if (raw == "true" || raw == "1") return true;
    if (raw == "false" || raw == "0") return false;
    return null;
  }

  static String _decodeOuterBase64Json(String content) {
    final raw = content.trim();
    if (raw.isEmpty) return raw;
    if (raw.startsWith("{") || raw.startsWith("[")) return raw;
    final decoded = safeDecodeBase64(raw).trim();
    if (decoded.startsWith("{") || decoded.startsWith("[")) return decoded;
    return raw;
  }

  static void _sanitizeUnsupportedConfigFields(String tempFilePath) {
    try {
      final bytes = File(tempFilePath).readAsBytesSync();
      final content = utf8.decode(bytes, allowMalformed: true).trim();
      if (content.isEmpty || !content.startsWith("{")) {
        return;
      }
      final decoded = jsonDecode(content);
      final sanitized = _removeKeyRecursively(decoded, "ok24_meta");
      File(tempFilePath).writeAsStringSync(jsonEncode(sanitized));
    } catch (_) {
      // Not a JSON profile; keep original content.
    }
  }

  static dynamic _removeKeyRecursively(dynamic value, String keyToRemove) {
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (key == keyToRemove) continue;
        out[key] = _removeKeyRecursively(entry.value, keyToRemove);
      }
      return out;
    }
    if (value is List) {
      return value.map((e) => _removeKeyRecursively(e, keyToRemove)).toList();
    }
    return value;
  }

  Future<void> expandRemoteLinesInParallel({
    required String tempFilePath,
    required DioHttpClient httpClient,
    required CancelToken cancelToken,
    required Ref ref,
    int parallelism = 4,
    bool proxyOnly = false,
    bool directOnly = false,
    bool disableRetry = false,
  }) async {
    final content = await File(tempFilePath).readAsString();
    final lines = content.split('\n');

    final results = List<String?>.filled(lines.length, null);

    int index = 0;

    Future<void> worker() async {
      while (true) {
        if (cancelToken.isCancelled) return;

        final currentIndex = index++;
        if (currentIndex >= lines.length) return;

        final line = lines[currentIndex];

        // Non-URL
        if (!line.startsWith('http://') && !line.startsWith('https://')) {
          results[currentIndex] = line.trim();
          continue;
        }

        try {
          final tmpPath = '$tempFilePath.$currentIndex';

          await httpClient.download(
            line,
            tmpPath,
            cancelToken: cancelToken,
            userAgent: ref.read(ConfigOptions.useXrayCoreWhenPossible)
                ? httpClient.userAgent.replaceAll('ZEON', 'ZEONX')
                : null,
            proxyOnly: proxyOnly,
            directOnly: directOnly,
            disableRetry: disableRetry,
          );

          results[currentIndex] = (await File(tmpPath).readAsString()).trim();
        } catch (err) {
          if (err is DioException && CancelToken.isCancel(err)) {
            return;
          }
          results[currentIndex] = '';
        }
      }
    }

    // Start workers
    await Future.wait(List.generate(parallelism, (_) => worker()));

    if (results.any((e) => e != null)) {
      final newContent = results.join("\n");
      await File(tempFilePath).writeAsString(newContent);
    }
  }

  static Either<ProfileFailure, Map<String, dynamic>> populateHeaders({
    required String content,
    Map<String, dynamic>? remoteHeaders,
  }) => Either.tryCatch(() {
    final contentHeaders = _parseHeadersFromContent(content);
    return _mergeAndValidateHeaders(contentHeaders, remoteHeaders ?? {});
  }, ProfileFailure.unexpected);

  static Map<String, dynamic> _mergeAndValidateHeaders(
    Map<String, dynamic> contentHeaders,
    Map<String, dynamic> remoteHeaders,
  ) {
    for (final entry in contentHeaders.entries) {
      if (!remoteHeaders.keys.contains(entry.key)) {
        remoteHeaders[entry.key] = entry.value;
      }
    }
    final headers = <String, dynamic>{};
    for (final entry in remoteHeaders.entries) {
      if (allowedProfileHeaders.contains(entry.key) && entry.value != null && entry.value.toString().isNotEmpty) {
        headers[entry.key] = entry.value;
      }
    }
    return headers;
  }

  static Map<String, dynamic> _parseHeadersFromContent(String content) {
    final headers = <String, dynamic>{};
    final content_ = safeDecodeBase64(content);
    final lines = content_.split("\n");
    final linesToProcess = lines.length < 10 ? lines.length : 10;
    for (int i = 0; i < linesToProcess; i++) {
      final line = lines[i];
      if (line.startsWith("#") || line.startsWith("//")) {
        final index = line.indexOf(':');
        if (index == -1) continue;
        final key = line.substring(0, index).replaceFirst(RegExp("^#|//"), "").trim().toLowerCase();
        final value = line.substring(index + 1).trim();
        headers[key] = value;
      }
    }
    return headers;
  }

  static SubscriptionInfo? _parseSubscriptionInfo(String subInfoStr) {
    final values = subInfoStr.split(';');
    final map = {for (final v in values) v.split('=').first.trim(): num.tryParse(v.split('=').second.trim())?.toInt()};
    if (map case {"upload": final upload?, "download": final download?, "total": final total, "expire": var expire}) {
      final total1 = (total == null || total == 0) ? infiniteTrafficThreshold + 1 : total;
      expire = (expire == null || expire == 0) ? infiniteTimeThreshold : expire;
      return SubscriptionInfo(
        upload: upload,
        download: download,
        total: total1,
        expire: DateTime.fromMillisecondsSinceEpoch(expire * 1000),
      );
    }
    return null;
  }

  static DateTime? _parseFlexibleExpire(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return null;

    final parsed = DateTime.tryParse(value);
    if (parsed != null) {
      return parsed.toUtc();
    }

    final asInt = int.tryParse(value);
    if (asInt != null) {
      // Accept both unix seconds and unix milliseconds.
      final ms = asInt >= 1_000_000_000_000 ? asInt : asInt * 1000;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    }

    final asDouble = double.tryParse(value);
    if (asDouble != null) {
      final intVal = asDouble.toInt();
      final ms = intVal >= 1_000_000_000_000 ? intVal : intVal * 1000;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    }

    return null;
  }

  static String? _readNormalizedStatus(Map<String, dynamic> root) {
    final ok24 = root["ok24_meta"];
    final profile = root["profile"];
    final ok24Map = ok24 is Map<String, dynamic> ? ok24 : const <String, dynamic>{};
    final profileMap = profile is Map<String, dynamic> ? profile : const <String, dynamic>{};
    final candidates = <dynamic>[ok24Map["status"], root["status"], profileMap["status"]];
    for (final candidate in candidates) {
      final raw = candidate?.toString().trim();
      if (raw == null || raw.isEmpty) continue;
      final decoded = safeDecodeBase64(raw).trim().toLowerCase();
      if (decoded == "active" || decoded == "inactive") return decoded;
      final plain = raw.toLowerCase();
      if (plain == "active" || plain == "inactive") return plain;
    }
    return null;
  }

  static DateTime? _readExpiresAt(Map<String, dynamic> root) {
    final ok24 = root["ok24_meta"];
    final profile = root["profile"];
    final ok24Map = ok24 is Map<String, dynamic> ? ok24 : const <String, dynamic>{};
    final profileMap = profile is Map<String, dynamic> ? profile : const <String, dynamic>{};
    final candidates = <dynamic>[
      ok24Map["expires_at"],
      root["expires_at"],
      root["expiresAt"],
      profileMap["expires_at"],
      profileMap["expiresAt"],
    ];
    for (final candidate in candidates) {
      final raw = candidate?.toString().trim();
      if (raw == null || raw.isEmpty) continue;
      final decoded = safeDecodeBase64(raw).trim();
      final parsed = _parseFlexibleExpire(decoded) ?? _parseFlexibleExpire(raw);
      if (parsed != null) return parsed;
    }
    return null;
  }

  static SubscriptionInfo? _parseSubscriptionInfoFromZeonHtml(String content) {
    final normalizedContent = _decodeOuterBase64Json(content);
    final idIndex = normalizedContent.indexOf('id="zeon-data"');
    final altIdIndex = normalizedContent.indexOf("id='zeon-data'");
    final targetIndex = idIndex >= 0 ? idIndex : altIdIndex;
    if (targetIndex < 0) {
      return null;
    }

    final openTagStart = normalizedContent.lastIndexOf("<script", targetIndex);
    if (openTagStart < 0) {
      return null;
    }
    final openTagEnd = normalizedContent.indexOf(">", targetIndex);
    if (openTagEnd < 0) {
      return null;
    }

    final closeTagIndex = normalizedContent.indexOf("</script>", openTagEnd + 1);
    if (closeTagIndex == -1) {
      return null;
    }
    final rawJson = normalizedContent.substring(openTagEnd + 1, closeTagIndex).trim();
    if (rawJson.isEmpty) {
      return null;
    }

    try {
      final root = jsonDecode(rawJson);
      if (root is! Map<String, dynamic>) {
        return null;
      }
      final profile = root["profile"];
      final profileMap = profile is Map<String, dynamic> ? profile : const <String, dynamic>{};

      final rawExpire =
          profileMap["expires_at"]?.toString() ??
          profileMap["expiresAt"]?.toString() ??
          root["expires_at"]?.toString() ??
          root["expiresAt"]?.toString();
      if (rawExpire == null || rawExpire.isEmpty) {
        return null;
      }
      final parsedExpire = _parseFlexibleExpire(rawExpire);
      if (parsedExpire == null) return null;

      final now = DateTime.now().toUtc();
      final status = (profileMap["status"]?.toString() ?? root["status"]?.toString())?.toLowerCase();
      final expire = status == "inactive" && parsedExpire.isAfter(now)
          ? now.subtract(const Duration(seconds: 1))
          : parsedExpire.toUtc();

      return SubscriptionInfo(
        upload: 0,
        download: 0,
        total: infiniteTrafficThreshold + 1,
        expire: expire,
        webPageUrl:
            root["profile-web-page-url"]?.toString() ??
            root["profileWebPageUrl"]?.toString() ??
            root["openUrl"]?.toString(),
        supportUrl:
            root["support-url"]?.toString() ??
            root["supportUrl"]?.toString() ??
            root["siteFaqTroubleshootingUrl"]?.toString(),
      );
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static Either<ProfileFailure, ProfileEntity> parse({required String tempFilePath, required ProfileEntity profile}) =>
      Either.tryCatch(() {
        final rawContent = tempFilePath.isEmpty ? '' : File(tempFilePath).readAsStringSync();
        final normalizedContent = _decodeOuterBase64Json(rawContent);
        final headers = Map<String, dynamic>.from(profile.populatedHeaders ?? {});
        // Ensure metadata from raw JSON body reaches parse stage, but do not
        // clobber canonical naming headers already provided by transport.
        final extractedMeta = _extractOk24MetaHeaders(normalizedContent);
        for (final entry in extractedMeta.entries) {
          if (entry.key == "profile-title") {
            final existing = headers["profile-title"]?.toString().trim() ?? "";
            if (existing.isNotEmpty) continue;
          }
          headers[entry.key] = entry.value;
        }
        var name = '';
        if (profile.userOverride?.name case final String oName when oName.isNotEmpty) {
          name = oName;
        }

        if (headers['profile-title'] case final String titleHeader when name.isEmpty) {
          if (titleHeader.startsWith("base64:")) {
            name = utf8.decode(base64.decode(titleHeader.replaceFirst("base64:", "")));
          } else {
            name = titleHeader.trim();
          }
        }
        if (headers['content-disposition'] case final String contentDispositionHeader when name.isEmpty) {
          final regExp = RegExp('filename="([^"]*)"');
          final match = regExp.firstMatch(contentDispositionHeader);
          if (match != null && match.groupCount >= 1) {
            name = match.group(1) ?? '';
          }
        }
        if (profile case RemoteProfileEntity(:final url)) {
          if (Uri.parse(url).fragment case final fragment when name.isEmpty) {
            name = fragment;
          }
          if (url.split("/").lastOrNull case final part? when name.isEmpty) {
            final pattern = RegExp(r"\.(json|yaml|yml|txt)[\s\S]*");
            name = part.replaceFirst(pattern, "");
          }
        }
        name = parseProfileName(name);
        if (name.isBlank) {
          switch (profile) {
            case RemoteProfileEntity():
              name = "Remote Profile";

            case LocalProfileEntity():
              name = protocol(File(tempFilePath).readAsStringSync());
          }
        }
        name = parseProfileName(name);

        if (headers['enable-warp'].toString() == 'true' || profile.userOverride?.enableWarp == true) {
          final value = {'enable': true, 'mode': 'warp_over_proxy'};
          headers['warp'] = value;
          headers['warp2'] = value;
        }

        if (headers['enable-fragment'].toString() == 'true' || profile.userOverride?.enableFragment == true) {
          headers['tls-tricks'] = {'enable-fragment': true};
        }

        final isAutoUpdateDisable = profile.userOverride?.isAutoUpdateDisable ?? false;
        ProfileOptions? options;
        if (profile.userOverride?.updateInterval case final int updateInterval
            when updateInterval > 0 && !isAutoUpdateDisable) {
          options = ProfileOptions(updateInterval: Duration(hours: updateInterval));
        }
        if (headers['profile-update-interval'] case final String updateIntervalStr
            when options == null && !isAutoUpdateDisable) {
          final updateInterval = Duration(hours: int.parse(updateIntervalStr));
          options = ProfileOptions(updateInterval: updateInterval);
        }

        SubscriptionInfo? subInfo;
        if (headers['subscription-userinfo'] case final String subInfoStr) {
          subInfo = _parseSubscriptionInfo(subInfoStr);
        }
        subInfo ??= _parseSubscriptionInfoFromZeonHtml(normalizedContent);
        try {
          final decoded = jsonDecode(normalizedContent);
          if (decoded is Map<String, dynamic>) {
            final jsonStatus = _readNormalizedStatus(decoded);
            final jsonExpire = _readExpiresAt(decoded);
            final now = DateTime.now().toUtc();
            if (jsonStatus == "inactive") {
              final expire = (jsonExpire != null && jsonExpire.isAfter(now))
                  ? now.subtract(const Duration(seconds: 1))
                  : (jsonExpire ?? now.subtract(const Duration(seconds: 1)));
              subInfo = subInfo == null
                  ? SubscriptionInfo(upload: 0, download: 0, total: infiniteTrafficThreshold + 1, expire: expire)
                  : subInfo.copyWith(expire: expire);
            } else if (jsonStatus == "active" && jsonExpire != null) {
              subInfo = subInfo == null
                  ? SubscriptionInfo(upload: 0, download: 0, total: infiniteTrafficThreshold + 1, expire: jsonExpire)
                  : subInfo.copyWith(expire: jsonExpire);
            } else if (jsonExpire != null) {
              subInfo = subInfo == null
                  ? SubscriptionInfo(upload: 0, download: 0, total: infiniteTrafficThreshold + 1, expire: jsonExpire)
                  : subInfo.copyWith(expire: jsonExpire);
            }
          }
        } catch (_) {
          // Non-JSON content; ignore.
        }
        final ok24Status = headers['ok24-status']?.toString().toLowerCase();
        final now = DateTime.now().toUtc();
        DateTime? ok24Expire;
        if (headers['ok24-expires-at'] case final String ok24ExpiresAt) {
          ok24Expire = _parseFlexibleExpire(ok24ExpiresAt);
        }
        if (ok24Status != null) {
          if (ok24Status == "inactive") {
            final inactiveExpire = (ok24Expire != null && ok24Expire.isAfter(now))
                ? now.subtract(const Duration(seconds: 1))
                : (ok24Expire ?? now.subtract(const Duration(seconds: 1)));
            subInfo = subInfo == null
                ? SubscriptionInfo(upload: 0, download: 0, total: infiniteTrafficThreshold + 1, expire: inactiveExpire)
                : subInfo.copyWith(expire: inactiveExpire);
          } else if (ok24Status == "active") {
            final activeExpire = ok24Expire ?? subInfo?.expire;
            if (activeExpire != null) {
              subInfo = subInfo == null
                  ? SubscriptionInfo(upload: 0, download: 0, total: infiniteTrafficThreshold + 1, expire: activeExpire)
                  : subInfo.copyWith(expire: activeExpire);
            }
          }
        } else if (ok24Expire != null) {
          subInfo = subInfo == null
              ? SubscriptionInfo(upload: 0, download: 0, total: infiniteTrafficThreshold + 1, expire: ok24Expire)
              : subInfo.copyWith(expire: ok24Expire);
        }

        if (subInfo != null) {
          if (headers['profile-web-page-url'] case final String profileWebPageUrl when isUrl(profileWebPageUrl)) {
            subInfo = subInfo.copyWith(webPageUrl: profileWebPageUrl);
          }
          if (headers['support-url'] case final String profileSupportUrl when isUrl(profileSupportUrl)) {
            subInfo = subInfo.copyWith(supportUrl: profileSupportUrl);
          }
        }

        headers.removeWhere(
          (key, value) => !allowedOverrideConfigs.contains(key) || value == null || value.toString().isEmpty,
        );

        final profileOverrideStr = jsonEncode({for (final key in headers.keys) key: headers[key]});

        return profile.map(
          remote: (rp) => rp.copyWith(
            name: name,
            lastUpdate: DateTime.now(),
            options: options,
            subInfo: subInfo,
            profileOverride: profileOverrideStr,
          ),
          local: (lp) => lp.copyWith(name: name, lastUpdate: DateTime.now(), profileOverride: profileOverrideStr),
        );
      }, ProfileFailure.unexpected);

  static String protocol(String content) {
    if (content.contains("[Interface]")) {
      return ProxyType.wireguard.label;
    }
    final lines = content.split('\n');
    String? name;
    for (final line in lines) {
      final uri = Uri.tryParse(line);
      if (uri == null) continue;
      final fragment = uri.hasFragment ? _decodeServerFragment(uri.fragment.split(" -> ")[0]) : null;
      name ??= switch (uri.scheme) {
        'ss' => fragment ?? ProxyType.shadowsocks.label,
        'ssconf' => fragment ?? ProxyType.shadowsocks.label,
        'vmess' => ProxyType.vmess.label,
        'vless' => fragment ?? ProxyType.vless.label,
        'trojan' => fragment ?? ProxyType.trojan.label,
        'tuic' => fragment ?? ProxyType.tuic.label,
        'hy2' || 'hysteria2' => fragment ?? ProxyType.hysteria2.label,
        'hy' || 'hysteria' => fragment ?? ProxyType.hysteria.label,
        'ssh' => fragment ?? ProxyType.ssh.label,
        'wg' => fragment ?? ProxyType.wireguard.label,
        'awg' => fragment ?? ProxyType.awg.label,
        'shadowtls' => fragment ?? ProxyType.shadowtls.label,
        'mieru' => fragment ?? ProxyType.mieru.label,
        'warp' => fragment ?? ProxyType.warp.label,
        _ => null,
      };
    }
    return name ?? ProxyType.unknown.label;
  }

  static Map<String, dynamic> applyProfileOverride(Map<String, dynamic> main, String? profileOverride) {
    if (profileOverride == null) return main;
    if (profileOverride.contains("{")) {
      final profileOverrideMap = jsonDecode(profileOverride) as Map<String, dynamic>;
      return _mergeJson(main, profileOverrideMap);
    } else {
      return main;
    }
  }

  static Map<String, dynamic> _mergeJson(Map<String, dynamic> main, Map<String, dynamic> override) {
    override.forEach((key, value) {
      if (main.containsKey(key)) {
        if (main[key] is Map<String, dynamic> && value is Map<String, dynamic>) {
          main[key] = _mergeJson(main[key] as Map<String, dynamic>, value);
        } else {
          main[key] = value;
        }
      } else {
        main[key] = value;
      }
    });
    return main;
  }
}
