import 'dart:async';

import 'package:accessibility_tools/accessibility_tools.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:upgrader/upgrader.dart';
import 'package:zeon/core/app_info/app_info_provider.dart';
import 'package:zeon/core/device/android_tv_provider.dart';
import 'package:zeon/core/localization/locale_extensions.dart';
import 'package:zeon/core/localization/locale_preferences.dart';
import 'package:zeon/core/localization/translation_context.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/model/constants.dart';
import 'package:zeon/core/model/environment.dart';
import 'package:zeon/core/notification/app_notice_host.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/core/router/dialog/dialog_notifier.dart';
import 'package:zeon/core/router/go_router/go_router_notifier.dart';
import 'package:zeon/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:zeon/core/theme/app_theme.dart';
import 'package:zeon/core/theme/system_bars_style.dart';
import 'package:zeon/core/theme/theme_preferences.dart';
import 'package:zeon/core/widget/app_visual_effects.dart';
import 'package:zeon/core/widget/tv_display_layout.dart';
import 'package:zeon/features/app_update/notifier/app_update_notifier.dart';
import 'package:zeon/features/connection/widget/connection_wrapper.dart';
import 'package:zeon/features/notifications/data/notification_data_providers.dart';
import 'package:zeon/features/per_app_proxy/overview/per_app_proxy_service_notifier.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/notifier/profiles_update_notifier.dart';
import 'package:zeon/features/profile/personal/personal_sync.dart';
import 'package:zeon/features/proxy/active/active_proxy_notifier.dart';
import 'package:zeon/features/shortcut/shortcut_wrapper.dart';
import 'package:zeon/features/system_tray/notifier/system_tray_notifier.dart';
import 'package:zeon/features/window/widget/window_wrapper.dart';
import 'package:zeon/features/window/widget/windows_caption_sync.dart';
import 'package:zeon/utils/utils.dart';
import 'package:zeon/zeoncore/zeon_core_service_provider.dart';

bool _debugAccessibility = false;
bool isOnPauseCalled = false;

class App extends ConsumerWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      TvDisplayLayout(isTelevision: ref.watch(androidTvProvider).valueOrNull ?? false, child: const _AppContent());
}

class _AppContent extends HookConsumerWidget with WidgetsBindingObserver, PresLogger {
  const _AppContent();

  void onInactive(WidgetRef ref) {
    if (PlatformUtils.isDesktop) return;
    // Android enters inactive during transient system UI (e.g. VPN permission dialog).
    // Closing front core here causes unnecessary start/stop flapping.
    loggy.info("skip closeFront on inactive");
  }

  void onPause(WidgetRef ref) {
    if (PlatformUtils.isDesktop) return;
    isOnPauseCalled = true;
    unawaited(ref.read(zeonCoreServiceProvider).closeFront());
  }

  void onResume(WidgetRef ref) {
    // if (PlatformUtils.isDesktop) return;
    final coreService = ref.read(zeonCoreServiceProvider);
    coreService.recordAppResume();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!ref.context.mounted) return;
      ref.invalidate(themePreferencesProvider);
      unawaited(coreService.init());
      ref.invalidate(activeProxyNotifierProvider);
      if (isOnPauseCalled && PlatformUtils.isAndroid) ref.invalidate(perAppProxyServiceProvider);
      isOnPauseCalled = false;
      unawaited(ref.read(notificationPollingServiceProvider).onForeground());
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    setupStateListener(ref);
    final router = ref.watch(goRouterNotiferProvider);
    final locale = ref.watch(localePreferencesProvider);
    final themeMode = ref.watch(themePreferencesProvider);
    final lowPowerMode = ref.watch(Preferences.lowPowerMode);
    final theme = AppTheme(themeMode, locale.preferredFontFamily);
    final appInfo = ref.watch(appInfoProvider).requireValue;
    final upgrader = appInfo.release == Release.googlePlay ? ref.watch(upgraderProvider) : null;
    final activeBreakpoint = Breakpoint(context).activeBreakpoint;

    ref.listen(foregroundProfilesUpdateNotifierProvider, (_, _) {});
    if (PlatformUtils.isAndroid || PlatformUtils.isDesktop) {
      ref.listen(perAppProxyServiceProvider, (_, _) {});
    }
    if (PlatformUtils.isDesktop) ref.listen(systemTrayNotifierProvider, (_, _) {});
    ref.listen(Preferences.remoteNotifications, (_, _) {
      unawaited(ref.read(notificationPollingServiceProvider).configurePlatformSchedulers());
    });

    // updating ActiveBreakpointNotifier value
    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(ref.read(notificationPollingServiceProvider).start());
      });
      return null;
    }, const []);
    useEffect(() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(activeBreakpointNotifierProvider.notifier).update(activeBreakpoint);
      });
      return null;
    }, [activeBreakpoint]);
    useEffect(() {
      if (appInfo.release != Release.general) return null;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final newVersion = await ref.read(appUpdateNotifierProvider.notifier).checkAutomatically();
        if (!context.mounted || newVersion == null) return;
        await ref
            .read(dialogNotifierProvider.notifier)
            .showNewVersion(currentVersion: appInfo.presentVersion, newVersion: newVersion, canIgnore: false);
      });
      return null;
    }, [appInfo.release]);
    return WindowWrapper(
      ShortcutWrapper(
        ConnectionWrapper(
          MaterialApp.router(
            routerConfig: router,
            locale: locale.flutterLocale,
            supportedLocales: AppLocaleUtils.supportedLocales,
            localizationsDelegates: const [InterfaceTranslationsDelegate(), ...GlobalMaterialLocalizations.delegates],
            debugShowCheckedModeBanner: false,
            themeAnimationDuration: lowPowerMode ? Duration.zero : kThemeAnimationDuration,
            themeMode: themeMode.flutterThemeMode,
            theme: theme.lightTheme(null),
            darkTheme: theme.darkTheme(null),
            title: Constants.appName,
            builder: (context, child) {
              final theme = Theme.of(context);
              Widget appChild = AppNoticeHost(child: child ?? const SizedBox());
              if (upgrader != null) {
                appChild = UpgradeAlert(
                  upgrader: upgrader,
                  navigatorKey: router.routerDelegate.navigatorKey,
                  child: appChild,
                );
              }
              if (kDebugMode && _debugAccessibility) {
                appChild = AccessibilityTools(checkFontOverflows: true, child: appChild);
              }
              return AnnotatedRegion<SystemUiOverlayStyle>(
                value: systemBarsStyleFor(theme.brightness),
                child: WindowsCaptionSync(
                  style: WindowsCaptionStyle.fromMode(themeMode, MediaQuery.platformBrightnessOf(context)),
                  child: AppVisualEffects(lowPowerMode: lowPowerMode, child: appChild),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  void setupStateListener(WidgetRef ref) {
    final appLifecycleState = useAppLifecycleState();

    // Keep the service pool current while ZEON is visible. No background
    // service or open port is required. Profile changes also cover renewals.
    final visible = !kIsWeb && (appLifecycleState == null || appLifecycleState == AppLifecycleState.resumed);
    void syncPersonal() {
      if (ref.context.mounted) unawaited(ref.read(personalSyncProvider.notifier).refresh());
    }

    ref.listen(activeProfileProvider, (previous, next) {
      if (visible && next.hasValue) scheduleMicrotask(syncPersonal);
    });
    useEffect(() {
      if (!visible) return null;
      scheduleMicrotask(syncPersonal);
      final poll = Timer.periodic(const Duration(seconds: 90), (_) => syncPersonal());
      return poll.cancel;
    }, [visible]);

    useEffect(() {
      loggy.info("current app state");
      loggy.info(appLifecycleState);
      if (appLifecycleState == AppLifecycleState.paused) {
        onPause(ref);
      } else if (appLifecycleState == AppLifecycleState.inactive) {
        onInactive(ref);
      } else if (appLifecycleState == AppLifecycleState.resumed) {
        onResume(ref);
      }
      return null;
    }, [appLifecycleState]);
  }
}
