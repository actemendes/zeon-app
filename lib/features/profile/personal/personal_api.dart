import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/http_client/http_client_provider.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/mobile/data/mobile_conn_link_import_service.dart';
import 'package:zeon/features/notifications/data/notification_device_auth.dart';

typedef PersonalScope = ({int userId, String deviceId, String profileId});
typedef _Json = Map<String, dynamic>;

enum SupportAction { list, add, delete }

final _uuid = RegExp(r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$');
String _id(dynamic value) {
  if (value is! String || !_uuid.hasMatch(value)) throw const FormatException();
  return value;
}

String _config(dynamic value) {
  if (value is! String || value.trim().isEmpty || value.length > 256 * 1024) throw const FormatException();
  return value;
}

final class SupportRequest {
  SupportRequest._(this.id, this.action, this.expiresAt, this.targetId, this.config);
  final String id;
  final SupportAction action;
  final DateTime expiresAt;
  final String? targetId;
  final String? config;

  factory SupportRequest._parse(_Json data) {
    final action = SupportAction.values.byName(data['action'] as String);
    final expires = DateTime.parse(data['expires_at'] as String);
    if (!expires.isUtc || expires.isAfter(DateTime.now().add(const Duration(minutes: 15)))) {
      throw const FormatException();
    }
    final target = data['target_id'] as String?;
    if (action == SupportAction.delete && (target == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(target))) {
      throw const FormatException();
    }
    return SupportRequest._(
      _id(data['id']),
      action,
      expires,
      target,
      action == SupportAction.add ? _config(data['config']) : null,
    );
  }

  bool matches(SupportRequest other) =>
      id == other.id &&
      action == other.action &&
      expiresAt == other.expiresAt &&
      targetId == other.targetId &&
      config == other.config;
}

final class PersonalSnapshot {
  PersonalSnapshot._(this.assignments, this.requests);
  final List<({String id, String config})> assignments;
  final List<SupportRequest> requests;

  // Reject an incomplete or cross-account response. Only an explicit empty
  // assignments array for the current owner can revoke all service servers.
  factory PersonalSnapshot.parse(PersonalScope scope, _Json data) {
    final assignments = data['assignments'];
    final requests = data['requests'];
    if (data['user_id'] != scope.userId ||
        data['device_id'] != scope.deviceId ||
        assignments is! List ||
        assignments.length > 20 ||
        requests is! List ||
        requests.length > 20) {
      throw const FormatException();
    }
    final nodes = [
      for (final item in assignments.cast<_Json>()) (id: _id(item['id']), config: _config(item['config'])),
    ];
    final pending = requests.cast<_Json>().map(SupportRequest._parse).toList();
    if (nodes.map((s) => s.id).toSet().length != nodes.length ||
        pending.map((r) => r.id).toSet().length != pending.length) {
      throw const FormatException();
    }
    return PersonalSnapshot._(nodes, pending.where((r) => r.expiresAt.isAfter(DateTime.now())).toList());
  }
}

abstract interface class PersonalApi {
  Future<PersonalSnapshot> sync(PersonalScope scope, bool Function() current);
  Future<void> decide(PersonalScope scope, SupportRequest request, _Json body, bool Function() current);
}

final personalApiProvider = Provider<PersonalApi>(_DeviceApi.new);

// Deployments prior to this API challenge unknown /api/v1 routes for
// the shared key. Don't send that key or keep refreshing the device JWT.
final class PersonalApiUnavailable implements Exception {
  const PersonalApiUnavailable();
}

class _DeviceApi implements PersonalApi {
  _DeviceApi(this.ref);
  final Ref ref;
  DateTime? _retryAfter;

  @override
  Future<PersonalSnapshot> sync(PersonalScope scope, bool Function() current) async {
    if (_retryAfter?.isAfter(DateTime.now()) ?? false) throw const PersonalApiUnavailable();
    return PersonalSnapshot.parse(scope, await _send(scope, 'sync', current));
  }

  @override
  Future<void> decide(PersonalScope scope, SupportRequest request, _Json body, bool Function() current) async {
    final ack = await _send(scope, 'requests/${request.id}/decision', current, body);
    if (ack['id'] != request.id || ack['decision'] != body['decision']) throw StateError('Mismatched response');
  }

  Future<_Json> _send(PersonalScope scope, String path, bool Function() current, [_Json? body]) async {
    final client = ref.read(httpClientProvider);
    final origin = Uri.parse(MobileConnLinkImportService.apiBaseUrl);
    if (origin.scheme != 'https' || origin.userInfo.isNotEmpty) throw StateError('Invalid API origin');
    final url = origin.resolve('/api/v1/personal-servers/$path').toString();
    final auth = NotificationDeviceAuth(
      httpClient: client,
      preferences: ref.read(sharedPreferencesProvider).requireValue,
      directOnly: false,
      allowVpnRecovery: false,
    );
    for (var attempt = 0; attempt < 2; attempt++) {
      final jwt = await auth.resolveDeviceJwt(forceRefresh: attempt > 0).timeout(const Duration(seconds: 10));
      if (!current()) throw StateError('Expired session');
      final segments = jwt.split('.');
      if (segments.length != 3) throw StateError('Missing device token');
      final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(segments[1])))) as _Json;
      // Local fence against a cached token from a previous binding. The API
      // independently verifies the signature, active binding and organization.
      if (claims['user_id'] != scope.userId || claims['device_id'] != scope.deviceId) continue;
      final cancel = CancelToken();
      final timeout = Timer(const Duration(seconds: 12), () => cancel.cancel('deadline'));
      final headers = {'Authorization': 'Bearer $jwt', 'Accept': 'application/json'};
      try {
        final response = body == null
            ? await client.get<_Json>(
                url,
                headers: headers,
                cancelToken: cancel,
                disableRetry: true,
                allowVpnRecovery: false,
                operation: 'personal_sync',
              )
            : await client.post<_Json>(
                url,
                data: body,
                headers: headers,
                cancelToken: cancel,
                disableRetry: true,
                allowVpnRecovery: false,
                operation: 'personal_decision',
              );
        final json = response.data;
        if (json == null || json['ok'] != true || json['data'] is! _Json || !current()) {
          throw StateError('Invalid acknowledgement');
        }
        return json['data'] as _Json;
      } on DioException catch (error) {
        final code = error.response?.statusCode;
        final response = error.response?.data;
        final legacy =
            code == 401 &&
            response is Map &&
            response['error'] is Map &&
            (response['error'] as Map)['message'] == 'Valid x-api-key header is required.';
        if (body == null && (legacy || code == 404)) {
          _retryAfter = DateTime.now().add(const Duration(minutes: 15));
          throw const PersonalApiUnavailable();
        }
        if (code != 401 || attempt != 0) rethrow;
      } finally {
        timeout.cancel();
      }
    }
    throw StateError('Device identity mismatch');
  }
}
