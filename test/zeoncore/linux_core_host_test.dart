@TestOn('linux')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/core/model/directories.dart';
import 'package:zeon/zeoncore/core_interface/core_interface_desktop.dart';
import 'package:zeon/zeoncore/core_interface/linux_core_host.dart';

void main() {
  late Directory root;
  late Directories directories;

  setUp(() {
    root = Directory.systemTemp.createTempSync('zeon-core-host-');
    directories = (baseDir: root, workingDir: root, tempDir: root);
  });
  tearDown(() => root.deleteSync(recursive: true));

  String fakeCore(String body) {
    final file = File('${root.path}/zeon-core')..writeAsStringSync('#!/bin/sh\n$body\n');
    Process.runSync('chmod', ['755', file.path]);
    return file.path;
  }

  test('reports capabilities from the handshake and the exit of the process', () async {
    final exited = Completer<int>();
    final host = await LinuxCoreHost.start(
      directories,
      debug: false,
      executable: fakeCore('''echo 'log line'; echo '{"event":"ready","tun":true}'; sleep 0.2; exit 7'''),
      onExit: (_, code) => exited.complete(code),
    );
    expect(host.canCreateTun, isTrue);
    expect(host.isRunning, isTrue);
    expect(await exited.future, 7);
    expect(host.isRunning, isFalse);
  });

  test('fails when the core reports an error or exits before it is ready', () async {
    for (final body in ['''echo '{"event":"error","message":"boom"}'; sleep 5''', 'exit 3']) {
      await expectLater(
        LinuxCoreHost.start(directories, debug: false, executable: fakeCore(body), onExit: (_, _) {}),
        throwsStateError,
      );
    }
  });

  final core = File('hiddify-core/bin/linux/zeon-core');
  test(
    'drives the real core through its socket and restarts it after a crash',
    () async {
      final desktop = CoreInterfaceDesktop(useHostProcess: true, hostExecutable: core.absolute.path);
      expect(await desktop.setup(directories, false, 3), isEmpty);
      expect(await desktop.isActiveFg(), isTrue);

      final exit = desktop.watchUnexpectedCoreExits().first;
      Process.runSync('pkill', ['-9', '-f', root.path]);
      expect(await exit.timeout(const Duration(seconds: 5)), isNonZero);
      expect(await desktop.isActiveFg(), isFalse);
      expect(await desktop.stop(generation: 1), isTrue);

      expect(await desktop.setup(directories, false, 3), isEmpty);
      expect(await desktop.isActiveFg(), isTrue);
      Process.runSync('pkill', ['-f', root.path]);
      await desktop.watchUnexpectedCoreExits().first.timeout(const Duration(seconds: 15));
    },
    skip: core.existsSync() ? false : 'build the core with scripts/build_linux_deb.sh first',
  );
}
