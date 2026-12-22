@TestOn('linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/per_app_proxy/data/desktop_routing_rule_compiler.dart';
import 'package:zeon/features/per_app_proxy/data/linux_installed_apps_service.dart';

void main() {
  late Directory root;
  late LinuxInstalledAppsService service;

  void write(String path, List<int> bytes, {bool executable = false}) {
    final file = File('${root.path}$path')..createSync(recursive: true);
    file.writeAsBytesSync(bytes);
    if (executable) Process.runSync('chmod', ['755', file.path]);
  }

  void elf(String path, {int size = 8}) =>
      write(path, [0x7f, 0x45, 0x4c, 0x46, ...List<int>.filled(size, 0)], executable: true);
  void script(String path, String body) => write(path, '#!/bin/sh\n$body\n'.codeUnits, executable: true);
  void link(String path, String target) => Link('${root.path}$path').createSync('${root.path}$target', recursive: true);
  void entry(String id, String body) =>
      write('/usr/share/applications/$id.desktop', utf8.encode('[Desktop Entry]\nType=Application\n$body\n'));

  setUp(() {
    // Temporary paths may contain links, and the service resolves them.
    root = Directory(Directory.systemTemp.createTempSync('zeon-linux-apps-').resolveSymbolicLinksSync());
    service = LinuxInstalledAppsService(
      root: root.path,
      environment: const {'HOME': '/home/user', 'PATH': '/usr/bin:/snap/bin'},
      languageCode: 'ru',
    );
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('lists applications under the executable that owns their sockets', () async {
    elf('/usr/lib/firefox/firefox');
    link('/usr/bin/firefox', '/usr/lib/firefox/firefox');
    elf('/opt/google/chrome/chrome', size: 64);
    elf('/opt/google/chrome/chrome_crashpad_handler', size: 256);
    elf('/opt/google/chrome/nacl_helper');
    script('/opt/google/chrome/google-chrome', r'exec "$HERE/chrome" "$@"');
    link('/usr/bin/google-chrome-stable', '/opt/google/chrome/google-chrome');
    script('/usr/bin/gufw', 'exec python3 -m gufw');
    entry('firefox', 'Name=Firefox\nName[ru]=Файрфокс\nExec=firefox %u');
    entry('google-chrome', 'Name=Chrome\nExec=/usr/bin/google-chrome-stable %U');
    entry('gufw', 'Name=Gufw\nExec=gufw');
    entry('hidden', 'Name=Hidden\nExec=firefox\nNoDisplay=true');

    final apps = await service.getInstalledApps();

    expect(
      {for (final app in apps) app.name: app.packageName},
      {'Chrome': '/opt/google/chrome/chrome', 'Файрфокс': '/usr/lib/firefox/firefox'},
    );
    expect(service.processesFor('/opt/google/chrome/chrome').paths, [
      '/opt/google/chrome/chrome',
      '/opt/google/chrome/nacl_helper',
    ]);
  });

  test('hides system applications only on request', () async {
    elf('/usr/bin/gparted');
    entry('gparted', 'Name=GParted\nExec=env LANG=C "/usr/bin/gparted" %f\nCategories=GNOME;System;');
    expect(await service.getInstalledApps(), isEmpty);
    expect((await service.getInstalledApps(hideSystem: false)).single.packageName, '/usr/bin/gparted');
  });

  test('does not treat neighbours in shared directories as companions', () {
    elf('/usr/bin/curl');
    elf('/usr/bin/wget');
    expect(service.processesFor('/usr/bin/curl').paths, ['/usr/bin/curl']);
  });

  test('resolves a snap launcher to the programs of its current revision', () {
    elf('/usr/bin/snap');
    link('/snap/bin/chromium', '/usr/bin/snap');
    elf('/snap/chromium/3000/usr/lib/chromium-browser/chrome');
    link('/snap/chromium/current', '/snap/chromium/3000');
    script('/usr/bin/chromium-browser', 'exec /snap/bin/chromium "\$@"');

    expect(service.resolveExecutable('/usr/bin/chromium-browser'), '/snap/bin/chromium');
    expect(service.processesFor('/snap/bin/chromium').paths, ['/snap/chromium/3000/usr/lib/chromium-browser/chrome']);
  });

  test('matches Flatpak programs by name', () {
    const id = 'org.telegram.desktop';
    elf('/var/lib/flatpak/app/$id/current/active/files/bin/Telegram');
    final flatpak = service.parseDesktopEntry(
      '[Desktop Entry]\nType=Application\nName=Telegram\nExec=/usr/bin/flatpak run $id\nX-Flatpak=$id',
    )!;
    final identifier = service.resolveIdentifier(flatpak)!;
    expect(identifier, '/var/lib/flatpak/app/$id');
    final processes = service.processesFor(identifier);
    expect(processes.paths, isEmpty);
    expect(processes.names, ['Telegram']);
  });

  test('compiles Linux rules without changing paths or adding suffixes', () {
    final compiler = DesktopRoutingRuleCompiler(
      linuxProcessFinder: (id) => (paths: [id], names: id.endsWith('Telegram') ? const ['Telegram'] : const []),
    );
    final rules = compiler.compileAppRules(
      appIdentifiers: const ['/opt/App/Bin', '/x/Telegram', 'curl'],
      outbound: DesktopRoutingRuleCompiler.outboundDirect,
      ruleNamePrefix: 'test',
    );
    expect(rules, hasLength(2));
    expect(rules[0]['process_paths'], ['/opt/App/Bin', '/x/Telegram']);
    expect(rules[1]['process_names'], ['Telegram', 'curl']);
  });
}
