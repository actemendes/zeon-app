import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/preferences/general_preferences.dart';
import 'package:zeon/core/router/dialog/widgets/zeon_dialog.dart';
import 'package:zeon/features/proxy/active/ip_widget.dart';
import 'package:zeon/features/proxy/model/proxy_display_name.dart';
import 'package:zeon/features/settings/data/config_option_repository.dart';
import 'package:zeon/features/settings/widget/settings_help.dart';
import 'package:zeon/gen/translations.g.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

final _serverKindPattern = RegExp(
  r'(\|\s*)(БЫСТРЫЙ|СВЯЗЬ)(?=\s*(?:[⚡📱]\uFE0F?)?\s*(?:#?\s*\d+)?\s*(?:\||$))',
  caseSensitive: false,
  unicode: true,
);

class AutoSelectionGroup {
  const AutoSelectionGroup({required this.id, required this.title, required this.tags, this.countryCode});

  final String id;
  final String title;
  final Set<String> tags;
  final String? countryCode;
}

class AutoSelectionExclusions {
  const AutoSelectionExclusions({required this.groups, required this.outbounds, required this.hasAvailableOutbounds});

  final List<String> groups;
  final List<String> outbounds;
  final bool hasAvailableOutbounds;
}

bool _isAutoSelectionLeaf(OutboundInfo item) {
  final type = item.type.trim().toLowerCase();
  return !item.isGroup &&
      !isAutoSelectedOutbound(item) &&
      !item.tag.contains('§hide§') &&
      !shouldHideProxyOption(tag: item.tag, tagDisplay: item.tagDisplay) &&
      type != 'selector' &&
      type != 'urltest' &&
      type != 'balancer' &&
      type != 'custom';
}

String? _serverKind(OutboundInfo item) {
  for (final value in [item.tag, item.tagDisplay]) {
    final match = _serverKindPattern.firstMatch(value);
    if (match != null) return match.group(2)!.toUpperCase() == 'БЫСТРЫЙ' ? 'fast' : 'bypass';
  }
  return null;
}

List<AutoSelectionGroup> buildAutoSelectionGroups(Iterable<OutboundInfo> items, TranslationsEn translations) {
  final kinds = <String, Set<String>>{};
  final countries = <String, Set<String>>{};
  for (final item in items.where(_isAutoSelectionLeaf)) {
    final kind = _serverKind(item);
    if (kind != null) kinds.putIfAbsent(kind, () => <String>{}).add(item.tag);
    final country = resolveProxyCountryCode(
      tagDisplay: item.tagDisplay.isEmpty ? item.tag : item.tagDisplay,
      fallbackCountryCode: item.ipinfo.countryCode,
    );
    if (country != null) countries.putIfAbsent(country, () => <String>{}).add(item.tag);
  }
  final names = translations.pages.proxies.serverNames;
  final result = <AutoSelectionGroup>[
    for (final entry in kinds.entries)
      AutoSelectionGroup(
        id: 'kind:${entry.key}',
        title: entry.key == 'fast' ? names.fast : names.bypass,
        tags: entry.value,
      ),
    for (final entry in countries.entries)
      AutoSelectionGroup(
        id: 'country:${entry.key}',
        title: names.countries[entry.key] ?? entry.key,
        tags: entry.value,
        countryCode: entry.key,
      ),
  ];
  result.sort((a, b) {
    final aCountry = a.countryCode != null;
    final bCountry = b.countryCode != null;
    return aCountry == bCountry
        ? a.title.compareTo(b.title)
        : aCountry
        ? 1
        : -1;
  });
  return result;
}

AutoSelectionExclusions resolveAutoSelectionExclusions({
  required Iterable<OutboundInfo> items,
  required List<AutoSelectionGroup> groups,
  required Set<String> includedGroupIds,
  required Iterable<String> previousGroups,
  required Iterable<String> previousOutbounds,
}) {
  final leaves = items.where(_isAutoSelectionLeaf).toList();
  final currentTags = leaves.map((item) => item.tag).toSet();
  final currentGroupIds = groups.map((group) => group.id).toSet();
  final excludedGroups = <String>{
    // Keep exclusions for groups absent from this subscription, but allow a
    // visible group to be enabled again explicitly.
    ...previousGroups.where((id) => !currentGroupIds.contains(id)),
    ...groups.map((group) => group.id).where((id) => !includedGroupIds.contains(id)),
  };
  final excludedOutbounds = <String>{
    ...previousOutbounds.where((tag) => !currentTags.contains(tag)),
    for (final group in groups)
      if (excludedGroups.contains(group.id)) ...group.tags,
  };
  final hasAvailable = leaves.any(
    (item) =>
        !excludedOutbounds.contains(item.tag) &&
        !groups.any((group) => excludedGroups.contains(group.id) && group.tags.contains(item.tag)),
  );
  return AutoSelectionExclusions(
    groups: excludedGroups.toList()..sort(),
    outbounds: excludedOutbounds.toList()..sort(),
    hasAvailableOutbounds: hasAvailable,
  );
}

class AutoSelectionSettingsHintDialog extends StatelessWidget {
  const AutoSelectionSettingsHintDialog({super.key, required this.translations});

  final Translations translations;

  @override
  Widget build(BuildContext context) {
    return ZeonDialog(
      title: Text(translations.pages.proxies.autoSelectionSettings),
      content: Text(translations.pages.proxies.autoSelectionSettingsHint),
      actions: [
        FilledButton(
          key: const ValueKey('auto_selection_hint_done'),
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
          child: Text(translations.pages.proxies.autoSelectionSettingsHintAction),
        ),
      ],
    );
  }
}

class AutoSelectionSettingsButton extends HookConsumerWidget {
  const AutoSelectionSettingsButton({super.key, required this.group, required this.translations});

  final OutboundGroup? group;
  final Translations translations;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hintSeen = ref.watch(Preferences.autoSelectionSettingsHintSeen);
    final excludedGroups = ref.watch(ConfigOptions.autoSelectExcludedGroups);
    useEffect(() {
      if (group == null || hintSeen) return null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        // Mark before opening so repeated stream events cannot stack dialogs.
        ref.read(Preferences.autoSelectionSettingsHintSeen.notifier).update(true);
        showZeonDialog<void>(
          context,
          AutoSelectionSettingsHintDialog(translations: translations),
        );
      });
      return null;
    }, [group != null, hintSeen]);

    return Builder(
      builder: (buttonContext) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: () => showSettingsHelp(
          buttonContext,
          title: translations.pages.proxies.autoSelectionSettings,
          message: translations.settingsHelp.autoSelectionSettings,
        ),
        onSecondaryTap: () => showSettingsHelp(
          buttonContext,
          title: translations.pages.proxies.autoSelectionSettings,
          message: translations.settingsHelp.autoSelectionSettings,
        ),
        child: IconButton.filledTonal(
          key: const ValueKey('auto_selection_settings'),
          onPressed: group == null
              ? null
              : () async {
                  final result = await showZeonDialog<AutoSelectionExclusions>(
                    context,
                    AutoSelectionSettingsDialog(group: group!, translations: translations),
                  );
                  if (result == null) return;
                  await Future.wait([
                    ref.read(ConfigOptions.autoSelectExcludedGroups.notifier).update(result.groups),
                    ref.read(ConfigOptions.autoSelectExcludedOutbounds.notifier).update(result.outbounds),
                  ]);
                },
          style: IconButton.styleFrom(
            minimumSize: const Size(48, 48),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          icon: Badge(
            isLabelVisible: excludedGroups.isNotEmpty,
            smallSize: 8,
            child: const Icon(Icons.tune_rounded, size: 22),
          ),
        ),
      ),
    );
  }
}

class AutoSelectionSettingsDialog extends HookConsumerWidget {
  const AutoSelectionSettingsDialog({super.key, required this.group, required this.translations});

  final OutboundGroup group;
  final Translations translations;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final excludedGroups = ref.watch(ConfigOptions.autoSelectExcludedGroups);
    final excludedOutbounds = ref.watch(ConfigOptions.autoSelectExcludedOutbounds);
    final groups = useMemoized(() => buildAutoSelectionGroups(group.items, translations), [group, translations]);
    final included = useState(<String>{});
    useEffect(() {
      included.value = groups.map((group) => group.id).where((id) => !excludedGroups.contains(id)).toSet();
      return null;
    }, [groups]);
    final result = resolveAutoSelectionExclusions(
      items: group.items,
      groups: groups,
      includedGroupIds: included.value,
      previousGroups: excludedGroups,
      previousOutbounds: excludedOutbounds,
    );
    final typeGroups = groups.where((group) => group.countryCode == null);
    final countryGroups = groups.where((group) => group.countryCode != null);

    return ZeonDialog(
      title: Text(translations.pages.proxies.autoSelectionSettings),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(translations.pages.proxies.autoSelectionSettingsDescription),
          if (typeGroups.isNotEmpty) ...[
            const SizedBox(height: 20),
            _SectionTitle(title: translations.pages.proxies.autoSelectionServerTypes),
            for (final item in typeGroups)
              _GroupSwitch(
                key: ValueKey('auto_selection_group_${item.id}'),
                group: item,
                value: included.value.contains(item.id),
                onChanged: (value) {
                  final next = {...included.value};
                  value ? next.add(item.id) : next.remove(item.id);
                  included.value = next;
                },
              ),
          ],
          if (countryGroups.isNotEmpty) ...[
            const SizedBox(height: 20),
            _SectionTitle(title: translations.pages.proxies.autoSelectionCountries),
            for (final item in countryGroups)
              _GroupSwitch(
                key: ValueKey('auto_selection_group_${item.id}'),
                group: item,
                value: included.value.contains(item.id),
                onChanged: (value) {
                  final next = {...included.value};
                  value ? next.add(item.id) : next.remove(item.id);
                  included.value = next;
                },
              ),
          ],
          if (!result.hasAvailableOutbounds) ...[
            const SizedBox(height: 12),
            Text(
              translations.pages.proxies.autoSelectionAtLeastOne,
              key: const ValueKey('auto_selection_empty_pool_error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(translations.common.cancel)),
        FilledButton(
          key: const ValueKey('auto_selection_save'),
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          onPressed: result.hasAvailableOutbounds ? () => Navigator.of(context).pop(result) : null,
          child: Text(translations.common.save),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        title,
        style: TextStyle(
          fontFamily: 'Montserrat',
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    );
  }
}

class _GroupSwitch extends StatelessWidget {
  const _GroupSwitch({super.key, required this.group, required this.value, required this.onChanged});

  final AutoSelectionGroup group;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final Widget leading = group.countryCode != null
        ? IgnorePointer(child: IPCountryFlag(countryCode: group.countryCode, size: 28))
        : SizedBox(
            width: 28,
            height: 28,
            child: Icon(
              group.id == 'kind:fast' ? Icons.bolt_rounded : Icons.smartphone_rounded,
              size: 22,
              color: cs.onSurface,
            ),
          );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
          secondary: leading,
          title: Text(group.title),
          value: value,
          onChanged: onChanged,
        ),
      ),
    );
  }
}
