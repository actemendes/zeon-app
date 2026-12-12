import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android sends a single HTTPS request through the reviewed server.
/// Positive results are milliseconds. Never include server data in errors.
Future<int> probePersonalServer(String outboundJson) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return -3;
  const channel = MethodChannel('com.zeon.app/method');
  try {
    return await channel
            .invokeMethod<int>('probe_personal_server', outboundJson)
            .timeout(const Duration(seconds: 13), onTimeout: () => -1) ??
        -3;
  } on PlatformException {
    return -3;
  } on MissingPluginException {
    return -3;
  }
}
