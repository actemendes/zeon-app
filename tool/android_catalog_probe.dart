import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:zeon/features/profile/data/profile_parser.dart';

import 'runtime_core_snapshot.dart' show safeId;

/// Exercise a rendered ZEON subscription using the release core's isolated
/// HTTPS probe. No account, VPN consent, device routing or profile writes.
Future<void> runCatalogProbe(Directory directory, Map<String, Object?> result) async {
  result['phase'] = 'fixture';
  final fixture = File('${directory.path}/android-runtime-subscription.txt');
  late final String source;
  try {
    source = await fixture.readAsString();
  } finally {
    if (await fixture.exists()) await fixture.delete();
  }
  result['phase'] = 'normalize';
  final profile = jsonDecode(ProfileParser.normalizeContentForCoreImport(source)) as Map<String, dynamic>;
  final nodes = (profile['outbounds'] as List)
      .cast<Map<String, dynamic>>()
      .where((node) => !const {'direct', 'selector', 'urltest', 'block', 'dns'}.contains(node['type']))
      .toList();
  if (nodes.isEmpty || nodes.length > 500) throw StateError('Unexpected catalog size');
  const channel = MethodChannel('com.zeon.app/method');
  final samples = <String, List<Map<String, int>>>{};
  final ids = <String>[];
  for (final node in nodes) {
    final id = await safeId(node['tag'] as String);
    if (samples.containsKey(id)) throw StateError('Duplicate catalog identifier');
    ids.add(id);
    samples[id] = [];
  }
  result['samples'] = samples;
  final progress = File('${directory.path}/catalog-progress.json');
  for (var round = 0; round < 3; round++) {
    for (var index = 0; index < nodes.length; index++) {
      result['phase'] = 'wifi';
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      if (!interfaces.any((nic) => nic.name.startsWith('wlan'))) throw StateError('Wi-Fi required');
      result['phase'] = 'probe';
      final response = await channel
          .invokeMethod<Object>('probe_validation_catalog', jsonEncode(nodes[index]))
          .timeout(const Duration(seconds: 9));
      if (response is! String) throw StateError('Network changed, VPN active or probe busy');
      final value = jsonDecode(response) as Map<String, dynamic>;
      final api = value['apiMs'] as int;
      final internet = value['cloudflareMs'] as int;
      if (api < -1 || internet < -1) throw StateError('Invalid catalog entry or probe busy');
      samples[ids[index]]!.add({'api': api, 'internet': internet});
      final next = await File('${progress.path}.tmp').writeAsString(jsonEncode(samples));
      await next.rename(progress.path);
    }
  }
  result['phase'] = 'complete';
}
