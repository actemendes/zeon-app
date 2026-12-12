import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/router/dialog/dialog_notifier.dart';
import 'package:zeon/core/widget/keyboard_focus_outline.dart';
import 'package:zeon/features/home/notifier/home_connection_state_provider.dart';
import 'package:zeon/features/home/notifier/home_selected_proxy_provider.dart';
import 'package:zeon/features/proxy/active/active_proxy_notifier.dart';
import 'package:zeon/features/proxy/model/proxy_display_name.dart';
import 'package:zeon/features/proxy/widget/proxy_quality_indicator.dart';
import 'package:zeon/features/proxy/widget/proxy_server_icon.dart';
import 'package:zeon/utils/custom_loggers.dart';

class ActiveProxyFooter extends ConsumerWidget with InfraLogger {
  const ActiveProxyFooter({
    super.key,
    this.margin = const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    this.backgroundColor,
    this.desktop = false,
  });

  final EdgeInsetsGeometry margin;
  final Color? backgroundColor;
  final bool desktop;

  static const _panelRadius = 20.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connectionState = ref.watch(homeConnectionStateProvider);
    if (!connectionState.isConnected) {
      return const SizedBox.shrink();
    }

    final proxy = ref.watch(homeSelectedProxyProvider);
    final t = ref.watch(translationsProvider).requireValue;
    final isRechecking = proxy != null && outboundPingStatus(proxy) == ProxyPingStatus.checking;
    final placeholderLabel = proxy?.urlTestStatus == recoveringAutoSearchStatus
        ? t.pages.proxies.restoringConnection
        : isRechecking
        ? t.pages.proxies.checkingServers
        : t.pages.proxies.selectingBestServer;

    final theme = Theme.of(context);
    final displayInfo = proxy == null ? null : resolveOutboundDisplayInfo(proxy, translations: t);
    final serverTextColor = theme.brightness == Brightness.light
        ? theme.colorScheme.onSurface
        : theme.navigationBarTheme.labelTextStyle?.resolve(const <WidgetState>{})?.color ?? theme.colorScheme.onSurface;
    final navBarIconColor =
        theme.navigationBarTheme.iconTheme?.resolve(const <WidgetState>{})?.color ?? theme.colorScheme.onSurface;

    // Handle URL test in a way that won't trigger during build
    Future<void> handleUrlTest() async {
      try {
        if (!context.mounted) return;
        await ref.read(activeProxyNotifierProvider.notifier).urlTest("");
      } catch (e) {
        // Handle error here
        loggy.error("Error during URL test: $e");
      }
    }

    return Container(
      key: const ValueKey('home_server_picker'),
      margin: margin,
      decoration: BoxDecoration(
        color: backgroundColor ?? theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(_panelRadius),
        // boxShadow: [
        //   BoxShadow(
        //     color: theme.colorScheme.secondary.withValues(alpha: .21),
        //     blurRadius: 10,
        //     offset: const Offset(0, 4),
        //   ),
        // ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(_panelRadius),
          onTap: () => context.goNamed('proxies'),
          child: KeyboardFocusOutline(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: proxy == null || isRechecking
                  ? Semantics(
                      identifier: 'zeon.server-picker',
                      label: placeholderLabel,
                      button: true,
                      child: _ServerPickerPlaceholder(
                        label: placeholderLabel,
                        foregroundColor: serverTextColor,
                        iconColor: navBarIconColor,
                      ),
                    )
                  : Row(
                      children: [
                        InkWell(
                          onTap: () async {
                            await handleUrlTest();
                            await ref.read(dialogNotifierProvider.notifier).showProxyInfo(outboundInfo: proxy);
                          },
                          onLongPress: () {},
                          borderRadius: BorderRadius.circular(_panelRadius),
                          child: KeyboardFocusOutline(
                            child: ProxyServerIcon(
                              proxy: proxy,
                              color: serverTextColor,
                              countryCode: resolveProxyCountryCode(
                                tagDisplay: proxy.tagDisplay,
                                fallbackCountryCode: displayInfo?.countryCode ?? proxy.ipinfo.countryCode,
                              ),
                              size: 40,
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: SizedBox(
                            height: 40,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Semantics(
                                identifier: 'zeon.server-picker',
                                label: t.pages.proxies.activeProxy,
                                child: Text(
                                  displayInfo?.title ?? proxy.tagDisplay,
                                  style:
                                      (theme.navigationBarTheme.labelTextStyle?.resolve(const <WidgetState>{}) ??
                                              theme.textTheme.labelMedium)
                                          ?.copyWith(color: serverTextColor, fontWeight: FontWeight.w700),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Icon(desktop ? Icons.apps : Icons.chevron_right_rounded, color: navBarIconColor, size: 19),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ServerPickerPlaceholder extends StatelessWidget {
  const _ServerPickerPlaceholder({required this.label, required this.foregroundColor, required this.iconColor});

  final String label;
  final Color foregroundColor;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      key: const ValueKey('home_server_picker_loading'),
      children: [
        const SizedBox.square(dimension: 40, child: Center(child: _ServerPickerProgress())),
        const SizedBox(width: 14),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600, color: foregroundColor),
          ),
        ),
        const SizedBox(width: 14),
        Icon(Icons.apps, color: iconColor, size: 20),
      ],
    );
  }
}

class _ServerPickerProgress extends StatelessWidget {
  const _ServerPickerProgress();

  @override
  Widget build(BuildContext context) => MediaQuery.disableAnimationsOf(context)
      ? const Icon(Icons.sync_rounded, size: 20)
      : const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2));
}
