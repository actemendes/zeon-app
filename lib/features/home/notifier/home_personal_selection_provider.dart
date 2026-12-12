import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/home/notifier/home_selected_proxy_provider.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/profile/personal/personal_servers_service.dart';
import 'package:zeon/features/proxy/data/proxy_selection_persistence.dart';
import 'package:zeon/features/proxy/model/proxy_display_name.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

final homePersonalSelectionProvider = NotifierProvider.autoDispose<HomePersonalSelection, bool>(
  HomePersonalSelection.new,
);

class HomePersonalSelection extends AutoDisposeNotifier<bool> {
  String? _profileId;
  String? _lastLeaf;
  bool _lastWasAuto = false;

  @override
  bool build() {
    final profileId = ref.watch(activeProfileProvider.select((profile) => profile.valueOrNull?.id));
    if (_profileId != profileId) {
      _profileId = profileId;
      _lastLeaf = null;
      _lastWasAuto = false;
    }
    // The live server card already reconciles Android's session and the core.
    // Auto can change its leaf without the user ever opening the server list.
    final (live, auto) = ref.watch(
      homeSelectedProxyProvider.select((item) => (_leafTag(item), item != null && isAutoSelectedOutbound(item))),
    );
    if (live != null) {
      _lastLeaf = live;
      _lastWasAuto = auto;
    }
    if (live != null && isPersonalServerTag(live)) return true;
    final selected = live ?? _offlineChoice();
    if (selected != null && selected.startsWith(managedPersonalServerPrefix)) {
      final name = selected.substring(managedPersonalServerPrefix.length).split('§').first.trim();
      final managed = ref.watch(managedPersonalServersProvider);
      return managed.valueOrNull?.any((server) => server.name == name) ?? managed.isLoading;
    }
    if (selected == null || !selected.startsWith(personalServerPrefix)) return false;

    // Native labels omit the private suffix. A cached selector may also
    // reference a renamed or deleted endpoint, so verify the saved name.
    final name = selected.substring(personalServerPrefix.length).split('§').first.trim();
    final servers = ref.watch(personalServersProvider);
    return servers.valueOrNull?.any((server) => server.name == name) ?? servers.isLoading;
  }

  String? _offlineChoice() {
    final prefs = ref.watch(sharedPreferencesProvider).valueOrNull;
    if (prefs == null) return _lastLeaf;
    final selection = ProxySelectionPersistence(prefs);
    final pending = selection.readPending();
    final tag = pending?.groupTag == 'select' ? pending!.outboundTag : null;
    // If the user switched to Auto offline, our last manual server is no
    // longer evidence of Auto's actual target. Prefer the saved Auto row.
    return displayNameFromRealOutbound(tag) ??
        (tag == null || _lastWasAuto ? _lastLeaf : null) ??
        _snapshotLeaf(selection.readGroupSnapshot(), tag);
  }
}

String? _snapshotLeaf(OutboundGroup? group, String? pendingTag) {
  if (group == null) return null;
  final tag = pendingTag ?? group.selected;
  final item = findOutboundByTagOrDisplay(group.items, tag);
  return _leafTag(item) ?? displayNameFromRealOutbound(tag);
}

String? _leafTag(OutboundInfo? item) {
  if (item == null) return null;
  if (isAutoSelectedOutbound(item)) {
    if (isPersonalServerTag(item.groupSelectedTag)) return item.groupSelectedTag;
    return displayNameFromRealOutbound(item.groupSelectedTagDisplay) ??
        displayNameFromRealOutbound(item.groupSelectedTag) ??
        extractRealOutboundTag(item.tagDisplay);
  }
  if (isPersonalServerTag(item.tag)) return item.tag;
  return displayNameFromRealOutbound(item.tagDisplay) ?? displayNameFromRealOutbound(item.tag);
}
