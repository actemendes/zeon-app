import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:zeon/core/directories/android_working_directory_migration.dart';
import 'package:zeon/core/model/directories.dart';
import 'package:zeon/core/model/environment.dart';
import 'package:zeon/utils/custom_loggers.dart';
import 'package:zeon/utils/platform_utils.dart';

part 'directories_provider.g.dart';

@Riverpod(keepAlive: true)
class AppDirectories extends _$AppDirectories with InfraLogger {
  final _methodChannel = const MethodChannel("com.zeon.app/platform");

  @override
  Future<Directories> build() async {
    final Directories dirs;
    if (kIsWeb) {
      return (baseDir: Directory("."), workingDir: Directory("."), tempDir: Directory("."));
    }
    if (PlatformUtils.isIOS || PlatformUtils.isMacOS) {
      final paths = await _methodChannel.invokeMethod<Map>("get_paths");
      loggy.debug("paths: $paths");
      dirs = (
        baseDir: Directory(paths?["base"]! as String),
        workingDir: Directory(paths?["working"]! as String),
        tempDir: Directory(paths?["temp"]! as String),
      );
    } else if (PlatformUtils.isWindows &&
        Environment.isPortable &&
        await checkDirectoryAccess(getPortableDirectory())) {
      final portableDir = getPortableDirectory();
      dirs = (baseDir: portableDir, workingDir: portableDir, tempDir: await getTemporaryDirectory());
    } else {
      final baseDir = await getApplicationSupportDirectory();
      final workingDir = Platform.isAndroid ? await _getAndroidWorkingDirectory(baseDir) : baseDir;
      // /tmp is shared with other users, and temporary files include profiles.
      final tempDir = PlatformUtils.isLinux ? await getApplicationCacheDirectory() : await getTemporaryDirectory();
      dirs = (baseDir: baseDir, workingDir: workingDir, tempDir: tempDir);
    }

    if (!dirs.baseDir.existsSync()) {
      await dirs.baseDir.create(recursive: true);
    }
    if (!dirs.workingDir.existsSync()) {
      await dirs.workingDir.create(recursive: true);
    }
    if (!dirs.tempDir.existsSync()) {
      await dirs.tempDir.create(recursive: true);
    }
    if (PlatformUtils.isLinux) {
      // Profiles contain credentials, and the default umask lets others read.
      final result = await Process.run('chmod', ['700', dirs.baseDir.path, dirs.tempDir.path]);
      if (result.exitCode != 0) loggy.warning('Could not restrict access to the data directories');
    }

    return dirs;
  }

  Future<Directory> _getAndroidWorkingDirectory(Directory privateDirectory) async {
    try {
      final extDir = await getExternalStorageDirectory();
      if (extDir == null) return privateDirectory;

      final migrated = await AndroidWorkingDirectoryMigration.migrate(source: extDir, destination: privateDirectory);
      if (!migrated) {
        loggy.warning('Could not migrate Android working data to private storage');
        return extDir;
      }
      return privateDirectory;
    } catch (_) {
      loggy.warning('Could not inspect the legacy Android working directory');
      return privateDirectory;
    }
  }

  static Future<Directory> getDatabaseDirectory() async {
    if (kIsWeb) {
      return Directory(".");
    }
    if (PlatformUtils.isIOS || PlatformUtils.isMacOS) {
      return await getLibraryDirectory();
    } else if (PlatformUtils.isWindows &&
        Environment.isPortable &&
        await checkDirectoryAccess(getPortableDirectory())) {
      final portableDir = getPortableDirectory();
      return portableDir;
    } else if (PlatformUtils.isWindows || PlatformUtils.isLinux) {
      return await getApplicationSupportDirectory();
    }
    return await getApplicationDocumentsDirectory();
  }

  static Directory getPortableDirectory() {
    final exeDir = File(Platform.resolvedExecutable).parent;
    return Directory(p.join(exeDir.path, 'zeon_portable_data'));
  }

  static Future<bool> checkDirectoryAccess(Directory dir) async {
    final testFile = File(p.join(dir.path, 'access_test.txt'));

    try {
      if (!await dir.exists()) await dir.create(recursive: true);
      await testFile.writeAsString('Testing write permission...');
      await testFile.readAsString();
      await testFile.delete();
      return true;
    } catch (_) {
      return false;
    }
  }
}
