import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartx/dartx_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:installed_apps/index.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/model/region.dart';
import 'package:zeon/core/notification/in_app_notification_controller.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/core/router/dialog/dialog_notifier.dart';
import 'package:zeon/features/per_app_proxy/data/auto_selection_repository.dart';
import 'package:zeon/features/per_app_proxy/data/auto_selection_repository_provider.dart';
import 'package:zeon/features/per_app_proxy/data/desktop_installed_apps_service.dart';
import 'package:zeon/features/per_app_proxy/data/managed_application_routing.dart';
import 'package:zeon/features/per_app_proxy/data/selected_data_provider.dart';
import 'package:zeon/features/per_app_proxy/model/per_app_proxy_backup.dart';
import 'package:zeon/features/per_app_proxy/model/per_app_proxy_mode.dart';
import 'package:zeon/features/per_app_proxy/model/pkg_flag.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';
import 'package:zeon/utils/utils.dart';

part 'per_app_proxy_notifier.g.dart';

Set<String> managedApplicationPackagesForMode(
  ManagedApplicationConfig config,
  AppProxyMode mode, {
  ManagedApplicationPlatform platform = ManagedApplicationPlatform.android,
}) {
  final route = switch (mode) {
    AppProxyMode.include => ManagedApplicationRoute.vpn,
    AppProxyMode.exclude => ManagedApplicationRoute.direct,
  };
  return config.applications
      .where(
        (application) =>
            application.enabled &&
            application.platform == platform &&
            application.route == route,
      )
      .map((application) => application.stableIdentifier)
      .toSet();
}

@riverpod
class PerAppProxy extends _$PerAppProxy with AppLogger {
  late final AppProxyMode? _mode;
  Set<String> _managedPackages = const <String>{};

  @override
  Stream<Map<String, int>> build(AppProxyMode? mode) {
    _mode = mode;
    if (_mode == null) return Stream.value({});
    final managedConfig = ref.watch(managedApplicationConfigProvider.future);
    if (!PlatformUtils.isAndroid) {
      return Stream.fromFuture(() async {
        try {
          final config = await managedConfig;
          _managedPackages = managedApplicationPackagesForMode(
            config,
            mode!,
            platform: ManagedApplicationPlatform.windows,
          );
        } catch (_) {
          _managedPackages = const <String>{};
        }
      }()).asyncExpand((_) {
        return ref.watch(appProxyDataSourceProvider).watchAll(mode: _mode).map((entryList) {
          final result = <String, int>{for (final entry in entryList) entry.pkgName: entry.flags};
          for (final pkg in _managedPackages) {
            result[pkg] = PkgFlag.managedSelection.add(result[pkg] ?? 0);
          }
          return result;
        });
      });
    }
    return Stream.fromFuture(() async {
      final appsInfo = await InstalledApps.getInstalledApps(false);
      final config = await managedConfig;
      _managedPackages = managedApplicationPackagesForMode(config, mode!);
      return appsInfo;
    }()).asyncExpand((appsInfo) {
      final phonePkgs = appsInfo.map((e) => e.packageName).toSet();
      return ref.watch(appProxyDataSourceProvider).watchFilterForDisplay(phonePkgs: phonePkgs, mode: _mode).map((
        entryList,
      ) {
        final result = <String, int>{for (final entry in entryList) entry.pkgName: entry.flags};
        for (final pkg in _managedPackages.intersection(phonePkgs)) {
          result[pkg] = PkgFlag.managedSelection.add(result[pkg] ?? 0);
        }
        return result;
      });
    });
  }

  Future<void> _syncDesktopPreferencesIfNeeded() async {
    if (PlatformUtils.isAndroid || _mode == null) return;
    final entries = await ref.read(appProxyDataSourceProvider).watchAll(mode: _mode).first;
    final active = entries
        .where((e) => PkgFlag.isSelected(e.flags))
        .map((e) => e.pkgName)
        .toList(growable: false);
    final pref = _mode == AppProxyMode.include ? Preferences.includeApps : Preferences.excludeApps;
    await ref.read(pref.notifier).update(active);
  }

  Future<void> updatePkg(String pkg) async {
    loggy.info('Updationg $pkg status');
    if (_managedPackages.contains(pkg)) {
      await ref.read(appProxyDataSourceProvider).toggleManagedPkgOverride(pkg: pkg, mode: _mode!);
      await _syncDesktopPreferencesIfNeeded();
      return;
    }
    await ref.read(appProxyDataSourceProvider).updatePkg(pkg: pkg, mode: _mode!);
    await _syncDesktopPreferencesIfNeeded();
  }

  Future<void> addAndSelectDesktopApp(String rawExePath) async {
    final cleaned = DesktopInstalledAppsService.normalizeExecutablePath(rawExePath);
    if (cleaned == null) return;
    final currentCustom = ref.read(Preferences.desktopCustomApps);
    if (!currentCustom.any((item) => item.toLowerCase() == cleaned.toLowerCase())) {
      await ref.read(Preferences.desktopCustomApps.notifier).update(<String>[...currentCustom, cleaned]);
    }
    if (_mode == null) return;
    final currentFlags = state.valueOrNull?[cleaned] ?? 0;
    if (!PkgFlag.isSelected(currentFlags)) {
      await updatePkg(cleaned);
    }
  }

  Future<bool> applyAutoSelection() async {
    loggy.info('Performming auto selection');
    final t = ref.watch(translationsProvider).requireValue;
    final region = ref.watch(ConfigOptions.region);
    final rs = await ref.watch(autoSelectionRepoProvider).getByAppProxyMode(mode: _mode);
    switch (rs.$2) {
      case AutoSelectionResult.success:
        final autoList = rs.$1!;
        await ref.read(appProxyDataSourceProvider).applyAutoSelection(autoList: autoList, mode: _mode!);
        await ref.read(Preferences.autoAppsSelectionRegion.notifier).update(region);
        await ref.read(Preferences.autoAppsSelectionLastUpdate.notifier).update(DateTime.now());
        return true;
      case AutoSelectionResult.failure:
        ref
            .read(inAppNotificationControllerProvider)
            .showErrorToast(t.pages.settings.routing.perAppProxy.autoSelection.toast.failure);
        return false;
      case AutoSelectionResult.notFound:
        ref
            .read(inAppNotificationControllerProvider)
            .showInfoToast(
              t.pages.settings.routing.perAppProxy.autoSelection.toast.regionNotFound(
                region: ref.watch(ConfigOptions.region).name,
              ),
              duration: const Duration(seconds: 5),
            );
        return false;
    }
  }

  Future<void> revertForceDeselection() async {
    loggy.info('Reverting force deselection');
    await ref.read(appProxyDataSourceProvider).revertForceDeselection(mode: _mode!);
  }

  Future<void> clearAutoSelected() async {
    loggy.info('Clearing auto selected');
    await ref.read(appProxyDataSourceProvider).clearAutoSelected(mode: _mode!);
    await ref.watch(Preferences.autoAppsSelectionRegion.notifier).update(null);
    await ref.read(Preferences.autoAppsSelectionLastUpdate.notifier).update(null);
  }

  Future<void> clearAll() async {
    loggy.info('Clearing all items');
    await ref.read(appProxyDataSourceProvider).clearAll(mode: _mode!);
    await ref.watch(Preferences.autoAppsSelectionRegion.notifier).update(null);
    await _syncDesktopPreferencesIfNeeded();
  }

  Future<bool> importClipboard() async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final input = await Clipboard.getData(Clipboard.kTextPlain).then((value) => value?.text);
      await _importJson(input!);
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.import.success);
      return true;
    } catch (e, st) {
      loggy.warning("error importing from clipboard", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.import.failure);
      return false;
    }
  }

  Future<bool> importFile() async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
      final file = File(result!.files.single.path!);
      if (!await file.exists()) throw Exception('File does not exist: path = ${file.path}');
      final bytes = await file.readAsBytes();
      await _importJson(jsonDecode(utf8.decode(bytes)).toString());
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.import.success);
      return true;
    } catch (e, st) {
      loggy.warning("error importing config options from json file", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.import.failure);
      return false;
    }
  }

  Future<bool> exportClipboard() async {
    final t = ref.watch(translationsProvider).requireValue;
    try {
      final json = await _exportJson();
      await Clipboard.setData(ClipboardData(text: json));
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.export.clipboard.success);
      return true;
    } on PlatformException {
      ref
          .read(inAppNotificationControllerProvider)
          .showInfoToast(t.common.msg.export.clipboard.contentTooLarge, duration: const Duration(seconds: 5));
      return false;
    } catch (e, st) {
      loggy.warning("error exporting to clipboard", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.export.clipboard.failure);
      return false;
    }
  }

  Future<bool> exportFile() async {
    final t = ref.watch(translationsProvider).requireValue;
    try {
      final json = await _exportJson();
      final bytes = utf8.encode(jsonEncode(json));
      final outputFile = await FilePicker.platform.saveFile(
        fileName: 'per-app proxy.json',
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: bytes,
      );
      if (outputFile == null) return false;
      if (PlatformUtils.isDesktop) {
        final file = File(outputFile);
        if (file.extension != '.json') return false;
        if (!await file.exists()) await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes);
      }
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.export.file.success);
      return true;
    } catch (e, st) {
      loggy.warning("error exporting config options to json file", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.export.file.failure);
      return false;
    }
  }

  Future<bool> shareOnGithub() async {
    final t = ref.watch(translationsProvider).requireValue;
    final region = ref.watch(ConfigOptions.region);
    final mode = ref.watch(Preferences.perAppProxyMode).toAppProxy()!;
    assert(region != Region.other);
    final rs = await ref.read(autoSelectionRepoProvider).getByAppProxyMode(mode: mode, region: region);
    if (rs.$2 != AutoSelectionResult.success) return false;
    final autoList = rs.$1!;
    final userSelected =
        (await ref.read(appProxyDataSourceProvider).getPkgsByFlag(mode: mode, flag: PkgFlag.userSelection))
          ..removeWhere((pkg) => autoList.contains(pkg));
    final forceDeselected =
        (await ref.read(appProxyDataSourceProvider).getPkgsByFlag(mode: mode, flag: PkgFlag.forceDeselection))
          ..removeWhere((pkg) => !autoList.contains(pkg));

    if (userSelected.isNotEmpty || forceDeselected.isNotEmpty) {
      final agree = await ref
          .read(dialogNotifierProvider.notifier)
          .showConfirmation(
            title: t.dialogs.confirmation.perAppProxy.shareOnGithub.title,
            message: t.dialogs.confirmation.perAppProxy.shareOnGithub.msg,
            positiveBtnTxt: t.common.kContinue,
          );
      if (agree != true) return false;
      final title = '${region.name} | ${mode.present(t).title}';
      var body = const JsonEncoder.withIndent(
        '  ',
      ).convert({'addedPkgs': userSelected.toList(), 'removedPkgs': forceDeselected.toList()});
      body = '```\n$body\n```';
      UriUtils.tryLaunch(Uri.parse('https://github.com/zeon/Android-GFW-Apps/issues/new?title=$title&body=$body'));
      return true;
    } else {
      ref
          .read(inAppNotificationControllerProvider)
          .showInfoToast(
            t.pages.settings.routing.perAppProxy.autoSelection.toast.alreadyInAuto,
            duration: const Duration(seconds: 5),
          );
      return false;
    }
  }

  Future<void> _importJson(String input) async {
    final backup = PerAppProxyBackup.fromJson((jsonDecode(input) as Map).cast());
    await ref.read(appProxyDataSourceProvider).importPkgs(backup: backup);
  }

  Future<String> _exportJson() async {
    final ds = ref.read(appProxyDataSourceProvider);
    final backup = PerAppProxyBackup(
      include: PerAppProxyBackupMode(
        selected: await ds.getPkgsByFlag(mode: AppProxyMode.include, flag: PkgFlag.userSelection),
        deselected: await ds.getPkgsByFlag(mode: AppProxyMode.include, flag: PkgFlag.forceDeselection),
      ),
      exclude: PerAppProxyBackupMode(
        selected: await ds.getPkgsByFlag(mode: AppProxyMode.exclude, flag: PkgFlag.userSelection),
        deselected: await ds.getPkgsByFlag(mode: AppProxyMode.exclude, flag: PkgFlag.forceDeselection),
      ),
    );
    return const JsonEncoder.withIndent('  ').convert(backup.toJson());
  }
}
