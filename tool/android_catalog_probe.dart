import 'dart:convert';
import 'dart:io';

import 'package:zeon/features/profile/data/profile_parser.dart';
import 'package:zeon/features/profile/personal/personal_probe.dart';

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
  final samples = <String, List<int>>{};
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
      final elapsed = await probePersonalServer(jsonEncode(nodes[index]));
      if (elapsed == -2) throw StateError('VPN or probe busy');
      samples[ids[index]]!.add(elapsed);
      final next = await File('${progress.path}.tmp').writeAsString(jsonEncode(samples));
      await next.rename(progress.path);
    }
  }
  result['phase'] = 'complete';
}
