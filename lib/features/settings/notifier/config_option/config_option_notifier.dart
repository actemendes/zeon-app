import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartx/dartx_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:json_path/json_path.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/notification/in_app_notification_controller.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/features/connection/data/connection_data_providers.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/route_rules/data/managed_rule_set.dart';
import 'package:zeon/features/route_rules/data/managed_rule_set_sync.dart';
import 'package:zeon/features/route_rules/notifier/rules_notifier.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';
import 'package:zeon/utils/custom_loggers.dart';
import 'package:zeon/utils/platform_utils.dart';

part 'config_option_notifier.g.dart';

@Riverpod(keepAlive: true)
class ConfigOptionNotifier extends _$ConfigOptionNotifier with AppLogger {
  @override
  Future<bool> build() async {
    ref.onDispose(() {
      _restartTimer?.cancel();
      _restartTimer = null;
    });
    ref.listen(ConfigOptions.singboxConfigOptions, (previous, next) {
      if (previous == null || next == previous) return;
      if (previous.blockAds != next.blockAds) _verifyAdsCacheBeforeRestart = true;
      _scheduleRestart();
    }, fireImmediately: true);
    ref.listen(Preferences.disableMemoryLimit, (previous, next) {
      if (previous == null || next == previous) return;
      _scheduleRestart(force: true);
    });
    if (PlatformUtils.isAndroid || PlatformUtils.isDesktop) {
      ref.listen(Preferences.perAppProxyMode, (previous, next) {
        if (previous == null || next == previous) return;
        _scheduleRestart(force: true);
      });
      ref.listen(Preferences.includeApps, (previous, next) {
        if (_samePackages(previous, next)) return;
        _scheduleRestart(force: true);
      });
      ref.listen(Preferences.excludeApps, (previous, next) {
        if (_samePackages(previous, next)) return;
        _scheduleRestart(force: true);
      });
    }
    ref.listen(rulesNotifierProvider, (previous, next) {
      if (previous == null) return;
      _scheduleRestart(force: true);
    });
    return false;
  }

  Timer? _restartTimer;
  bool _forceRestart = false;
  bool _verifyAdsCacheBeforeRestart = false;

  bool _samePackages(List<String>? previous, List<String> next) =>
      previous != null && previous.length == next.length && previous.toSet().containsAll(next);

  void _scheduleRestart({Duration delay = const Duration(milliseconds: 200), bool force = false}) {
    _forceRestart |= force;
    _restartTimer?.cancel();
    _restartTimer = Timer(delay, _restartIfNeeded);
  }

  bool _readyForRestart() {
    final connection = ref.read(connectionNotifierProvider);
    final status = connection.asData?.value;
    if (connection.isLoading || status?.isSwitching == true) {
      _scheduleRestart(delay: const Duration(milliseconds: 250));
      return false;
    }

    if (status?.isConnected != true) {
      _forceRestart = false;
      _verifyAdsCacheBeforeRestart = false;
      return false;
    }
    return true;
  }

  Future<void> _restartIfNeeded() async {
    if (!_readyForRestart()) return;
    final request = _restartTimer;
    final repository = ref.read(connectionRepositoryProvider);
    final nextOptions = ref.read(ConfigOptions.singboxConfigOptions);
    if (!_forceRestart && nextOptions == repository.configOptionsSnapshot) return;

    if (_verifyAdsCacheBeforeRestart) {
      _verifyAdsCacheBeforeRestart = false;
      var hasManagedAds = false;
      try {
        final snapshot = await ref.read(managedRuleSetStoreProvider).readActiveBundle();
        hasManagedAds =
            snapshot?.bundle.ruleSets.any(
              (ruleSet) =>
                  ruleSet.metadata.id == 'ads' &&
                  ruleSet.metadata.format == ManagedRuleFormat.srs &&
                  ruleSet.metadata.applicablePreset == ManagedRulePreset.all,
            ) ??
            false;
      } on Object catch (error, stackTrace) {
        loggy.warning('failed to verify managed ads cache before restart', error, stackTrace);
      }
      if (!identical(request, _restartTimer)) return;
      if (!hasManagedAds) {
        loggy.warning('managed ads active/LKG is unavailable; restart will use embedded ads fallback');
      }
    }

    // Network re-verification may start during either read. A restart while
    // switching is ignored by ConnectionNotifier, so defer the latest request.
    final activeProfile = await ref.read(activeProfileProvider.future);
    if (!identical(request, _restartTimer) || !_readyForRestart()) return;
    _forceRestart = false;
    loggy.debug("config options changed, restarting connection");
    final t = ref.read(translationsProvider).requireValue;
    ref.read(inAppNotificationControllerProvider).showInfoToast(t.connection.reconnectMsg);
    await ref.read(connectionNotifierProvider.notifier).restartForConfigChange(activeProfile);
    if (identical(request, _restartTimer)) state = const AsyncData(false);
  }

  Future<String?> _exportJson(bool excludePrivate) async {
    try {
      final options = ref.read(ConfigOptions.singboxConfigOptions);
      Map map = options.toJson();
      if (excludePrivate) {
        for (final key in ConfigOptions.privatePreferencesKeys) {
          final query = key.split('.').map((e) => '["$e"]').join();
          final res = JsonPath('\$$query').read(map).firstOrNull;
          if (res != null) {
            map = res.pointer.remove(map)! as Map;
          }
        }
      }
      const encoder = JsonEncoder.withIndent('  ');
      return encoder.convert(map);
    } catch (e, st) {
      loggy.warning("error creating config options json", e, st);
      return null;
    }
  }

  Future<bool> exportJsonClipboard({bool excludePrivate = true}) async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final json = await _exportJson(excludePrivate);
      if (json == null) return false;
      await Clipboard.setData(ClipboardData(text: json));
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.export.clipboard.success);
      return true;
    } on PlatformException {
      ref
          .read(inAppNotificationControllerProvider)
          .showInfoToast(t.common.msg.export.clipboard.contentTooLarge, duration: const Duration(seconds: 5));
      return false;
    } catch (e, st) {
      loggy.warning("error exporting config options to clipboard", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.export.clipboard.failure);
      return false;
    }
  }

  Future<bool> exportJsonFile({bool excludePrivate = true}) async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final json = await _exportJson(excludePrivate);
      if (json == null) return false;
      final bytes = utf8.encode(json);
      final outputFile = await FilePicker.platform.saveFile(
        fileName: 'options.json',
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

  Future<void> _importJson(String input) async {
    if (jsonDecode(input) case final Map<String, dynamic> map) {
      for (final option in ConfigOptions.preferences.entries) {
        final query = option.key.split('.').map((e) => '["$e"]').join();
        final res = JsonPath('\$$query').read(map).firstOrNull;
        if (res?.value case final value?) {
          try {
            await ref.read(option.value.notifier).updateRaw(value);
          } catch (e) {
            loggy.debug("error updating [${option.key}]: $e", e);
          }
        }
      }
    }
  }

  Future<bool> importFromClipboard() async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final input = await Clipboard.getData(Clipboard.kTextPlain).then((value) => value?.text);
      if (input == null) return false;
      await _importJson(input);
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.import.success);
      return true;
    } catch (e, st) {
      loggy.warning("error importing config options from clipboard", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.import.failure);
      return false;
    }
  }

  Future<bool> importFromJsonFile() async {
    final t = ref.read(translationsProvider).requireValue;
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
      if (result == null) return false;
      final file = File(result.files.single.path!);
      if (!await file.exists()) return false;
      final bytes = await file.readAsBytes();
      await _importJson(utf8.decode(bytes));
      ref.read(inAppNotificationControllerProvider).showSuccessToast(t.common.msg.import.success);
      return true;
    } catch (e, st) {
      loggy.warning("error importing config options from json file", e, st);
      ref.read(inAppNotificationControllerProvider).showErrorToast(t.common.msg.import.failure);
      return false;
    }
  }

  Future<void> resetOption() async {
    for (final option in ConfigOptions.preferences.values) {
      await ref.read(option.notifier).reset();
    }
    ref.invalidateSelf();
  }
}
