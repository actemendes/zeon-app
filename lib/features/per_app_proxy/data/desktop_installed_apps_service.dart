import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:installed_apps/app_info.dart';
import 'package:zeon/features/per_app_proxy/data/linux_installed_apps_service.dart';
import 'package:zeon/features/per_app_proxy/data/windows_installed_apps_service.dart';
import 'package:zeon/utils/platform_utils.dart';

/// Application discovery for the current desktop platform.
abstract final class DesktopInstalledAppsService {
  static Future<List<AppInfo>> getInstalledApps({bool hideSystem = true}) => PlatformUtils.isLinux
      ? LinuxInstalledAppsService().getInstalledApps(hideSystem: hideSystem)
      : WindowsInstalledAppsService().getInstalledApps(hideSystem: hideSystem);

  /// Whether [value] identifies a desktop application, not a mobile package.
  static bool isApplicationIdentifier(String value) =>
      PlatformUtils.isLinux ? LinuxInstalledAppsService.isIdentifier(value) : value.toLowerCase().endsWith('.exe');

  static String? normalizeExecutablePath(String raw) {
    if (!PlatformUtils.isLinux) return WindowsInstalledAppsService.normalizeExecutablePath(raw);
    final trimmed = raw.trim();
    return LinuxInstalledAppsService.isIdentifier(trimmed) ? trimmed : null;
  }

  static String friendlyProgramName(String identifier) => PlatformUtils.isLinux
      ? LinuxInstalledAppsService.friendlyName(identifier)
      : WindowsInstalledAppsService.friendlyProgramName(identifier);

  static Uint8List? extractExecutableIcon(String identifier) => PlatformUtils.isLinux
      ? LinuxInstalledAppsService.cachedIcon(identifier)
      : WindowsInstalledAppsService.extractExecutableIcon(identifier);

  /// Label of the action that adds a program by its file.
  static String addExecutableLabel(String add) => PlatformUtils.isLinux ? '$add…' : '$add .exe';

  static Future<String?> pickExecutable() async {
    final result = PlatformUtils.isLinux
        ? await FilePicker.platform.pickFiles(initialDirectory: '/usr/bin')
        : await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const <String>['exe']);
    final path = result?.files.singleOrNull?.path?.trim() ?? '';
    if (path.isEmpty) return null;
    // Users pick launchers; the core sees the program behind them.
    return PlatformUtils.isLinux ? LinuxInstalledAppsService().resolveExecutable(path) ?? path : path;
  }
}
