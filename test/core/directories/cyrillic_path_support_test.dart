import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('Cyrillic installation and user path support', () {
    test('filesystem correctly handles directory and file paths with Cyrillic characters', () async {
      final tempRoot = Directory.systemTemp.createTempSync('zeon_cyrillic_test_');
      addTearDown(() {
        if (tempRoot.existsSync()) {
          tempRoot.deleteSync(recursive: true);
        }
      });

      // Simulate a Windows user directory with Cyrillic characters
      final cyrillicUserDir = Directory(p.join(tempRoot.path, 'Пользователь', 'AppData', 'Roaming', 'ZEON'));
      final cyrillicInstallDir = Directory(p.join(tempRoot.path, 'Программы', 'ZEON VPN'));

      expect(cyrillicUserDir.existsSync(), isFalse);
      expect(cyrillicInstallDir.existsSync(), isFalse);

      cyrillicUserDir.createSync(recursive: true);
      cyrillicInstallDir.createSync(recursive: true);

      expect(cyrillicUserDir.existsSync(), isTrue);
      expect(cyrillicInstallDir.existsSync(), isTrue);

      // Verify file write and read with Cyrillic content and paths
      final testConfigFile = File(p.join(cyrillicUserDir.path, 'config_тест.json'));
      const testContent = '{"status": "успешно", "путь": "кириллица"}';
      testConfigFile.writeAsStringSync(testContent, flush: true);

      expect(testConfigFile.existsSync(), isTrue);
      expect(testConfigFile.readAsStringSync(), equals(testContent));

      // Verify binary payload creation in install dir
      final testDll = File(p.join(cyrillicInstallDir.path, 'hiddify-core.dll'));
      testDll.writeAsBytesSync([0x4D, 0x5A, 0x90, 0x00], flush: true);
      expect(testDll.existsSync(), isTrue);
      expect(testDll.lengthSync(), equals(4));
    });

    test('runner.exe.manifest declares UTF-8 active code page', () {
      final manifestFile = File('windows/runner/runner.exe.manifest');
      expect(manifestFile.existsSync(), isTrue);
      final content = manifestFile.readAsStringSync();
      expect(
        content.contains('<activeCodePage xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>'),
        isTrue,
        reason: 'runner.exe.manifest must configure UTF-8 activeCodePage for Cyrillic path support',
      );
    });

    test('package_windows_installers.ps1 configures WorkingDir and UTF-8 ISS encoding', () {
      final packagerFile = File('scripts/package_windows_installers.ps1');
      expect(packagerFile.existsSync(), isTrue);
      final content = packagerFile.readAsStringSync();

      expect(
        content.contains(r'Name: "{autoprograms}\${displayName}"; Filename: "{app}\${exeName}"; WorkingDir: "{app}"'),
        isTrue,
        reason: 'Start menu shortcut must have WorkingDir set to {app}',
      );
      expect(
        content.contains(r'Name: "{autodesktop}\${displayName}"; Filename: "{app}\${exeName}"; WorkingDir: "{app}"'),
        isTrue,
        reason: 'Desktop shortcut must have WorkingDir set to {app}',
      );
      expect(
        content.contains(r'Filename: "{app}\${exeName}"; Description: "{cm:LaunchProgram,${displayName}}"; Flags: nowait postinstall skipifsilent; WorkingDir: "{app}"'),
        isTrue,
        reason: 'Post-install Run entry must have WorkingDir set to {app}',
      );
      expect(
        content.contains(r'Set-Content -LiteralPath $issPath -Value $iss -Encoding utf8 -NoNewline'),
        isTrue,
        reason: 'Inno Setup ISS file must be saved with UTF-8 encoding',
      );
    });

    test('core_interface_desktop.dart resolves hiddify-core.dll next to executable on Windows', () {
      final coreInterfaceFile = File('lib/zeoncore/core_interface/core_interface_desktop.dart');
      expect(coreInterfaceFile.existsSync(), isTrue);
      final content = coreInterfaceFile.readAsStringSync();

      expect(
        content.contains('File(Platform.resolvedExecutable).parent.path'),
        isTrue,
        reason: 'CoreInterfaceDesktop must resolve hiddify-core.dll next to resolvedExecutable on Windows',
      );
    });
  });
}
