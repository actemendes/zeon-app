import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android auto-exclusion harness mirrors the ConnectionWrapper config reconnect listener', () {
    final harness = File('tool/android_recovery_runtime.dart').readAsStringSync();
    final wrapper = File('lib/features/connection/widget/connection_wrapper.dart').readAsStringSync();
    expect(wrapper, contains('ref.listen(configOptionNotifierProvider'));
    expect(harness, contains('container.listen<AsyncValue<bool>>(configOptionNotifierProvider'));
    expect(harness, contains('notifier.reconnect(await container.read(activeProfileProvider.future))'));
    expect(harness, contains('configReconnect.close()'));
    expect(harness, contains('final manualGroup = await _selectorGroup();'));
    expect(harness, contains('Full manual selector dropped an excluded server'));
  });
}
