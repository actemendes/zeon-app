import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/features/home/notifier/home_personal_selection_provider.dart';
import 'package:zeon/features/home/widget/home_premium_access_view.dart';
import 'package:zeon/features/profile/data/subscription_url_policy.dart';
import 'package:zeon/features/profile/model/profile_entity.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/overview/external_subscription_account.dart';

const _debugSeedProfileEnabled = bool.fromEnvironment("debug_seed_profile_enabled");
const _debugSeedProfileRemainingDays = int.fromEnvironment("debug_seed_profile_remaining_days", defaultValue: -1);

final homeZeonSubscriptionProvider = Provider.autoDispose<RemoteProfileEntity?>((ref) {
  return switch (ref.watch(activeProfileProvider)) {
    AsyncData(value: final RemoteProfileEntity profile)
        when isZeonSubscriptionUrl(profile.url) && !ref.watch(homePersonalSelectionProvider) =>
      profile,
    _ => null,
  };
});

class HomePremiumAccessButton extends ConsumerWidget {
  const HomePremiumAccessButton({super.key, this.padding = const EdgeInsets.fromLTRB(16, 0, 16, 16)});

  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(homeZeonSubscriptionProvider);
    if (profile == null) return const SizedBox.shrink();

    final t = ref.watch(translationsProvider).requireValue;
    final rawRemainingDays = ref.watch(_remainingDaysProvider(profile.subInfo?.expire));
    return Padding(
      padding: padding,
      child: HomePremiumAccessView(
        remainingDays: rawRemainingDays,
        label: rawRemainingDays != null && rawRemainingDays >= 1 ? _buildPremiumLabel(t, rawRemainingDays) : '',
        title: t.pages.profileDetails.specialServers.headerLineOne,
        subtitle: t.pages.home.internetEverywhere,
        onPressed: () => unawaited(openExternalSubscriptionAccount(context, ref, profile)),
      ),
    );
  }
}

final _remainingDaysProvider = Provider.autoDispose.family<int?, DateTime?>((ref, expiry) {
  if (_debugSeedProfileEnabled && _debugSeedProfileRemainingDays != -1) {
    return _debugSeedProfileRemainingDays;
  }
  if (expiry == null) return null;
  final remaining = expiry.difference(DateTime.now());
  if (remaining <= Duration.zero) return 0;
  final days = remaining.inDays;
  // The last partial day still counts as one. Refresh at the next displayed
  // day boundary or expiry, and account for time spent in the background.
  final delay = days < 2 ? remaining : remaining - Duration(days: days);
  final timer = Timer(delay + const Duration(milliseconds: 1), ref.invalidateSelf);
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  ref.onDispose(lifecycle.dispose);
  return days < 1 ? 1 : days;
});

String _buildPremiumLabel(Translations t, int days) {
  return days > 10 ? t.pages.home.youArePremium : t.pages.home.premiumDaysRemaining(n: days);
}
