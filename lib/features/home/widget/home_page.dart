import 'package:dartx/dartx.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:go_router/go_router.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/router/bottom_sheets/bottom_sheets_notifier.dart';
import 'package:zeon/core/router/go_router/helper/active_breakpoint_notifier.dart';
import 'package:zeon/core/theme/theme_extensions.dart';
import 'package:zeon/core/ui/ui_names.dart';
import 'package:zeon/features/button_appearance/button_appearance.dart';
import 'package:zeon/features/home/notifier/home_connection_state_provider.dart';
import 'package:zeon/features/home/widget/connection_button.dart';
import 'package:zeon/features/home/widget/home_connection_layout.dart';
import 'package:zeon/features/home/widget/home_premium_access_button.dart';
import 'package:zeon/features/home/widget/new_year/bauble.dart';
import 'package:zeon/features/home/widget/new_year/new_year_scene.dart';
import 'package:zeon/features/home/widget/world_map_background.dart';
import 'package:zeon/features/home_tips/home_tip_card.dart';
import 'package:zeon/features/home_tips/home_tip_provider.dart';
import 'package:zeon/features/profile/data/profile_name_parser.dart';
import 'package:zeon/features/profile/model/profile_entity.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/notifier/profile_notifier.dart';
import 'package:zeon/features/proxy/active/active_proxy_card.dart';
import 'package:zeon/features/proxy/active/active_proxy_delay_indicator.dart';
import 'package:zeon/features/proxy/active/active_proxy_notifier.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';
import 'package:zeon/features/settings/notifier/recent_settings_notifier.dart';
import 'package:zeon/singbox/model/singbox_config_enum.dart';
import 'package:zeon/utils/platform_utils.dart';

class HomePage extends HookConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final subscriptionId = ref.watch(homeZeonSubscriptionProvider)?.id;
    final tip = subscriptionId == null ? null : ref.watch(homeTipProvider);
    final recentSetting = ref.watch(recentSettingsNotifierProvider);
    useEffect(() {
      if (subscriptionId == null) return null;
      Future.microtask(() {
        if (context.mounted && ref.read(homeZeonSubscriptionProvider)?.id == subscriptionId) {
          return ref.read(homeTipProvider.notifier).refresh();
        }
      });
      return null;
    }, [subscriptionId]);
    final buttonFaceKey = useMemoized(() => GlobalKey());
    final tipAnchor = useMemoized(() => LayerLink());
    final connectionState = ref.watch(homeConnectionStateProvider);
    final t = ref.watch(translationsProvider).requireValue;
    final activeProfile = ref.watch(activeProfileProvider);
    final isUpdatingProfile = switch (activeProfile.valueOrNull) {
      RemoteProfileEntity(:final id) => ref.watch(updateProfileNotifierProvider(id)).isLoading,
      _ => false,
    };
    final refreshAnimationController = useAnimationController(duration: const Duration(milliseconds: 900));
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    useEffect(() {
      if (isUpdatingProfile && !reduceMotion) {
        refreshAnimationController.repeat();
      } else {
        refreshAnimationController
          ..stop()
          ..reset();
      }
      return null;
    }, [isUpdatingProfile, reduceMotion, refreshAnimationController]);
    final breakpoint = Breakpoint(context);
    final mediaSize = MediaQuery.sizeOf(context);
    // Reserve room for the server and Premium rows in a short desktop
    // window. Switch to the existing landscape layout for large text too.
    final extraText = (MediaQuery.textScalerOf(context).scale(16) - 16).clamp(0.0, 16.0);
    final shortDesktopHeight = (breakpoint.isTablet() ? 640 : 600) + 7 * extraText;
    final compactHeight = breakpoint.isDesktop() || (PlatformUtils.isDesktop && breakpoint.isTablet())
        ? mediaSize.height - MediaQuery.paddingOf(context).vertical < shortDesktopHeight
        : mediaSize.width > mediaSize.height && mediaSize.height < Breakpoint.compactHeight;
    final subscriptionName = switch (activeProfile) {
      AsyncData(value: final profile?) when parseProfileName(profile.name).isNotBlank => parseProfileName(profile.name),
      _ => "anonymous",
    };
    final lastUpdate = switch (activeProfile.valueOrNull) {
      RemoteProfileEntity(:final lastUpdate) => lastUpdate,
      LocalProfileEntity(:final lastUpdate) => lastUpdate,
      _ => null,
    };
    final syncStatusText = _formatSyncStatus(lastUpdate, isUpdatingProfile, context, t);

    return LayoutBuilder(
      builder: (context, constraints) {
        return Stack(
          children: [
            Positioned.fill(
              child: WorldMapBackground(state: connectionState, buttonKey: buttonFaceKey),
            ),
            Scaffold(
              key: const ValueKey(UiNames.screenHome),
              backgroundColor: Colors.transparent,
              body: SafeArea(
                child: _HomeConnectionBody(
                  buttonFaceKey: buttonFaceKey,
                  desktop: breakpoint.isDesktop(),
                  compactHeight: compactHeight,
                  secure: _hasSecureConnection(ref),
                  tablet: breakpoint.isTablet(),
                  header: _HomeHeaderFrame(
                    mobile: breakpoint.isMobile(),
                    tipAnchor: tipAnchor,
                    child: Row(
                      children: [
                        Expanded(
                          child: _HomeAppBarTitle(
                            activeBreakpoint: breakpoint.activeBreakpoint,
                            compact: compactHeight,
                            internetLabel: t.pages.home.internet,
                            forYouLabel: t.pages.home.forYou,
                            subscriptionName: subscriptionName,
                            tipAnchor: tipAnchor,
                          ),
                        ),
                        if (!breakpoint.isMobile() && syncStatusText.isNotEmpty) ...[
                          const SizedBox(width: 12),
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: constraints.maxWidth / 3),
                            child: Text(
                              syncStatusText,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: 'Montserrat',
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: theme.colorScheme.onSurfaceVariant.withAlpha(217),
                              ),
                            ),
                          ),
                        ],
                        if (!breakpoint.isMobile() && recentSetting != null) ...[
                          const SizedBox(width: 12),
                          IconButton(
                            key: const ValueKey('home_recent_settings'),
                            tooltip: recentSetting.title(t),
                            style: IconButton.styleFrom(
                              backgroundColor: theme.colorScheme.surface,
                              fixedSize: const Size(48, 48),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                            onPressed: () => context.goNamed(recentSetting.routeName),
                            icon: Icon(recentSetting.icon, size: 22, color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ],
                        const SizedBox(width: 12),
                        IconButton(
                          key: const ValueKey('home_refresh'),
                          tooltip: t.common.update,
                          style: IconButton.styleFrom(
                            backgroundColor: theme.colorScheme.surface,
                            fixedSize: const Size(48, 48),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          ),
                          onPressed: isUpdatingProfile
                              ? null
                              : () async {
                                  final active = await ref.read(activeProfileProvider.future);
                                  if (active is! RemoteProfileEntity) return;
                                  await ref
                                      .read(updateProfileNotifierProvider(active.id).notifier)
                                      .updateProfile(active);
                                },
                          icon: RotationTransition(
                            turns: refreshAnimationController,
                            child: Icon(Icons.refresh_rounded, size: 22, color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (tip != null)
              Positioned.fill(
                child: CompositedTransformFollower(
                  link: tipAnchor,
                  showWhenUnlinked: false,
                  targetAnchor: Alignment.bottomLeft,
                  offset: const Offset(0, 8),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: breakpoint.isMobile()
                          ? (constraints.maxWidth - MediaQuery.paddingOf(context).horizontal - 32).clamp(
                              0.0,
                              double.infinity,
                            )
                          : (constraints.maxWidth - 32).clamp(0.0, compactHeight ? 240.0 : 360.0),
                      child: HomeTipCard(
                        content: tip,
                        padding: EdgeInsets.zero,
                        maxWidth: breakpoint.isMobile() ? double.infinity : 520,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

final newYearButtonProvider = FutureProvider.autoDispose<ButtonAppearance>((ref) => baubleAppearance(rootBundle));

class _HomeConnectionBody extends ConsumerWidget {
  const _HomeConnectionBody({
    required this.buttonFaceKey,
    required this.desktop,
    required this.compactHeight,
    required this.secure,
    required this.tablet,
    required this.header,
  });
  final GlobalKey buttonFaceKey;
  final bool desktop;
  final bool compactHeight;
  final bool secure;
  final bool tablet;
  final Widget header;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final festive = Theme.of(context).extension<HomeVisualTheme>()?.newYear ?? false;
    final bauble = festive ? ref.watch(newYearButtonProvider).valueOrNull : null;
    final phase = festive ? ref.watch(homeConnectionStateProvider).picturePhase : null;
    return LayoutBuilder(
      builder: (context, constraints) {
        final diameter = compactHeight ? (constraints.maxHeight < 340 ? 140.0 : 180.0) : ConnectionButton.diameter;
        final button = ConnectionButton(faceKey: buttonFaceKey, showStatus: false, appearanceOverride: bauble);
        final dial = compactHeight
            ? SizedBox.square(
                dimension: diameter,
                child: FittedBox(child: button),
              )
            : button;
        final content = SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: HomeConnectionLayout(
            key: const ValueKey('home_canvas'),
            viewportHeight: constraints.maxHeight,
            desktop: desktop || (tablet && PlatformUtils.isDesktop),
            compact: compactHeight,
            header: header,
            dial: phase == null
                ? dial
                : NewYearDial(
                    diameter: diameter,
                    viewportHeight: constraints.maxHeight,
                    compact: compactHeight,
                    child: dial,
                  ),
            status: desktop || compactHeight
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _HomeConnectionPanel(showPremium: desktop || tablet),
                      if (compactHeight && secure) const _HomeSecureCaption(),
                    ],
                  )
                : Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [const _HomeMobileStatus(), if (secure) const _HomeSecureCaption()],
                    ),
                  ),
            footer: desktop || compactHeight
                ? const SizedBox.shrink()
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (PlatformUtils.isWindows || PlatformUtils.isLinux)
                        _HomeQuickSettingsButton(label: MaterialLocalizations.of(context).showMenuTooltip),
                      const ActiveProxyFooter(margin: EdgeInsets.zero),
                      if (tablet) const HomePremiumAccessButton(padding: EdgeInsets.only(top: 12)),
                    ],
                  ),
          ),
        );
        if (phase == null) return content;
        return Stack(
          fit: StackFit.expand,
          children: [
            NewYearScene(phase: phase, diameter: diameter, compact: compactHeight, dialKey: buttonFaceKey),
            content,
          ],
        );
      },
    );
  }
}

bool _hasSecureConnection(WidgetRef ref) {
  final delay = ref.watch(activeProxyNotifierProvider).valueOrNull?.urlTestDelay ?? 0;
  return ref.watch(homeConnectionStateProvider).isConnected &&
      delay > 0 &&
      delay < 65000 &&
      ref.watch(ConfigOptions.enableWarp) &&
      ref.watch(ConfigOptions.warpDetourMode) == WarpDetourMode.warpOverProxy;
}

class _HomeSecureCaption extends ConsumerWidget {
  const _HomeSecureCaption();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final t = ref.watch(translationsProvider).requireValue;
    return Padding(
      key: const ValueKey('home_secure_caption'),
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.shield_outlined, size: 16, color: cs.secondary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              t.connection.secure,
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: 'Montserrat', fontSize: 14, height: 1.5, color: cs.secondary),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeMobileStatus extends ConsumerWidget {
  const _HomeMobileStatus();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final state = ref.watch(homeConnectionStateProvider);
    final t = ref.watch(translationsProvider).requireValue;
    return Container(
      key: const ValueKey('home_mobile_status'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(99)),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 14,
        runSpacing: 8,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: state.isConnected ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 9),
              Flexible(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    state.present(t).label.replaceAll('\n', ' '),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Montserrat',
                      fontSize: 16,
                      height: 1.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (state.isConnected) const ActiveProxyDelayIndicator(compact: true),
        ],
      ),
    );
  }
}

class _HomeConnectionPanel extends ConsumerWidget {
  const _HomeConnectionPanel({this.showPremium = true});
  final bool showPremium;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final t = ref.watch(translationsProvider).requireValue;
    final connectionState = ref.watch(homeConnectionStateProvider);
    final isConnected = connectionState.isConnected;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final status = Semantics(
      liveRegion: true,
      child: Text(
        connectionState.present(t).label.replaceAll('\n', ' '),
        textAlign: TextAlign.center,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: (theme.navigationBarTheme.labelTextStyle?.resolve(const <WidgetState>{}) ?? theme.textTheme.labelMedium)
            ?.copyWith(fontFamily: 'Montserrat', height: 1.5, fontWeight: FontWeight.w600),
      ),
    );
    final quickSettings = _HomeQuickSettingsButton(label: t.pages.home.quickSettings, embedded: true);

    final content = Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: LayoutBuilder(
              builder: (context, bounds) {
                const ping = ActiveProxyDelayIndicator(compact: true);
                final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
                if (isConnected && bounds.maxWidth < 300 * textScale) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      status,
                      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [ping, quickSettings]),
                    ],
                  );
                }
                return Row(
                  children: isConnected
                      ? [
                          const Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FittedBox(fit: BoxFit.scaleDown, child: ping),
                            ),
                          ),
                          Expanded(flex: 2, child: status),
                          Expanded(
                            child: Align(alignment: Alignment.centerRight, child: quickSettings),
                          ),
                        ]
                      : [const SizedBox(width: 40), Expanded(child: status), SizedBox(width: 40, child: quickSettings)],
                );
              },
            ),
          ),
          if (isConnected) ...[
            const SizedBox(height: 12),
            ActiveProxyFooter(desktop: true, margin: EdgeInsets.zero, backgroundColor: theme.colorScheme.surface),
          ],
          if (showPremium) const HomePremiumAccessButton(padding: EdgeInsets.only(top: 12)),
        ],
      ),
    );

    return Material(
      key: const ValueKey('home_desktop_connection_panel'),
      color: theme.colorScheme.secondaryContainer,
      borderRadius: BorderRadius.circular(34),
      clipBehavior: Clip.antiAlias,
      child: reduceMotion
          ? content
          : AnimatedSize(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeInOutCubic,
              alignment: Alignment.topCenter,
              child: content,
            ),
    );
  }
}

class _HomeQuickSettingsButton extends ConsumerWidget {
  const _HomeQuickSettingsButton({required this.label, this.embedded = false});

  final String label;
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!PlatformUtils.isWindows && !PlatformUtils.isLinux) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final backgroundColor = theme.navigationBarTheme.backgroundColor ?? theme.colorScheme.surface;
    final foregroundColor =
        theme.navigationBarTheme.iconTheme?.resolve(const <WidgetState>{})?.color ?? theme.colorScheme.onSurface;

    return Padding(
      padding: embedded ? EdgeInsets.zero : const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Align(
        alignment: Alignment.centerRight,
        widthFactor: embedded ? 1 : null,
        heightFactor: embedded ? 1 : null,
        child: Semantics(
          key: const ValueKey("profile_quick_settings"),
          label: label,
          button: true,
          child: Material(
            color: embedded ? theme.colorScheme.surface : backgroundColor,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: Tooltip(
              message: label,
              preferBelow: false,
              child: IconButton(
                iconSize: 20,
                constraints: const BoxConstraints.tightFor(width: 40, height: 40),
                padding: EdgeInsets.zero,
                icon: Icon(Icons.vpn_key, color: foregroundColor),
                onPressed: () => ref.read(bottomSheetsNotifierProvider.notifier).showQuickSettings(),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeHeaderFrame extends StatelessWidget {
  const _HomeHeaderFrame({required this.mobile, required this.tipAnchor, required this.child});
  final bool mobile;
  final LayerLink tipAnchor;
  final Widget child;

  @override
  Widget build(BuildContext context) => CompositedTransformTarget(
    link: tipAnchor,
    child: Container(
      key: const ValueKey('home_header_panel'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(24),
      ),
      child: child,
    ),
  );
}

class _HomeAppBarTitle extends StatelessWidget {
  const _HomeAppBarTitle({
    required this.activeBreakpoint,
    required this.internetLabel,
    required this.forYouLabel,
    required this.subscriptionName,
    required this.tipAnchor,
    this.compact = false,
  });
  final bool compact;
  final Breakpoints activeBreakpoint;
  final String internetLabel;
  final String forYouLabel;
  final String subscriptionName;
  final LayerLink tipAnchor;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final mobile = activeBreakpoint == Breakpoints.mobile;
    final headerStyle = TextStyle(
      fontFamily: 'Unbounded',
      fontSize: 18,
      height: 1.15,
      fontWeight: FontWeight.w600,
      color: cs.onSurface,
    );
    final name = subscriptionName.toUpperCase();
    final nameStyle = mobile
        ? headerStyle.copyWith(fontSize: 20, fontWeight: FontWeight.w700)
        : headerStyle.copyWith(fontSize: compact ? 20 : 22, height: 1.1, fontWeight: FontWeight.w700);
    return LayoutBuilder(
      builder: (context, constraints) {
        var nameWraps = false;
        if ((mobile || compact || MediaQuery.textScalerOf(context).scale(18) > 18) && constraints.hasBoundedWidth) {
          final painter = TextPainter(
            text: TextSpan(text: name, style: DefaultTextStyle.of(context).style.merge(nameStyle)),
            maxLines: 1,
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            locale: Localizations.maybeLocaleOf(context),
          )..layout(maxWidth: constraints.maxWidth);
          nameWraps = painter.didExceedMaxLines;
          painter.dispose();
        }
        return Column(
          key: const ValueKey('home_header_text'),
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!nameWraps) ...[
              Text(
                '$internetLabel $forYouLabel'.toUpperCase(),
                style: mobile
                    ? headerStyle.copyWith(fontSize: 14, fontWeight: FontWeight.w400)
                    : compact
                    ? headerStyle.copyWith(fontSize: 14)
                    : headerStyle,
              ),
              SizedBox(
                height: mobile || compact
                    ? 2
                    : activeBreakpoint == Breakpoints.desktop
                    ? 3
                    : 8,
              ),
            ],
            Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: nameStyle),
          ],
        );
      },
    );
  }
}

String _formatSyncStatus(DateTime? lastUpdate, bool isUpdating, BuildContext context, TranslationsEn t) {
  if (isUpdating) return Localizations.localeOf(context).languageCode == 'ru' ? 'Обновление...' : 'Updating...';
  if (lastUpdate == null) return '';
  final diff = DateTime.now().difference(lastUpdate);
  final isRu = Localizations.localeOf(context).languageCode == 'ru';
  if (diff.inMinutes < 1) {
    return isRu ? 'Обновлено только что' : 'Updated just now';
  } else if (diff.inHours < 1) {
    return isRu ? 'Обновлено ${diff.inMinutes} мин назад' : 'Updated ${diff.inMinutes}m ago';
  } else if (diff.inDays < 1) {
    return isRu ? 'Обновлено ${diff.inHours} ч назад' : 'Updated ${diff.inHours}h ago';
  } else {
    return DateFormat.MMMd().format(lastUpdate);
  }
}
