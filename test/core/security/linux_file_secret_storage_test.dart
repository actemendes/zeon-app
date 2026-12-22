@TestOn('linux')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/core/security/linux_file_secret_storage.dart';

void main() {
  late Directory root;
  late LinuxFileSecretStorage storage;
  const options = <String, String>{};

  setUp(() {
    root = Directory.systemTemp.createTempSync('zeon-secrets-');
    storage = LinuxFileSecretStorage(directory: () async => root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('keeps concurrent writes and restores them after a restart', () async {
    await Future.wait([for (var i = 0; i < 20; i++) storage.write(key: 'key$i', value: 'value$i', options: options)]);
    await storage.delete(key: 'key0', options: options);

    final restarted = LinuxFileSecretStorage(directory: () async => root);
    expect(await restarted.readAll(options: options), hasLength(19));
    expect(await restarted.read(key: 'key7', options: options), 'value7');
    expect(await restarted.containsKey(key: 'key0', options: options), isFalse);
  });

  test('is readable only by the owner', () async {
    await storage.write(key: 'key', value: 'secret', options: options);
    final file = File('${root.path}/${LinuxFileSecretStorage.fileName}');
    expect(file.statSync().mode & 0x1ff, 0x180);
    expect(root.listSync(), hasLength(1));
  });

  test('a damaged file is reported instead of being replaced', () async {
    final file = File('${root.path}/${LinuxFileSecretStorage.fileName}')..writeAsStringSync('{');
    await expectLater(storage.write(key: 'key', value: 'value', options: options), throwsFormatException);
    expect(file.readAsStringSync(), '{');
    file.deleteSync();
    await storage.write(key: 'key', value: 'value', options: options);
    expect(await storage.read(key: 'key', options: options), 'value');
  });
}
