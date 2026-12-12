import 'package:flutter/material.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/proxy/active/ip_widget.dart';
import 'package:zeon/features/proxy/model/proxy_display_name.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

class ProxyServerIcon extends StatelessWidget {
  const ProxyServerIcon({
    super.key,
    required this.proxy,
    required this.countryCode,
    required this.size,
    required this.color,
  });

  final OutboundInfo proxy;
  final String? countryCode;
  final double size;
  final Color color;

  bool get _isPersonal {
    final auto = isAutoSelectedOutbound(proxy);
    final tag = auto ? proxy.groupSelectedTag : proxy.tag;
    if (isPersonalServerTag(tag)) return true;
    // Android session labels omit the technical suffix of the selected leaf.
    final label = auto
        ? displayNameFromRealOutbound(proxy.groupSelectedTagDisplay) ?? extractRealOutboundTag(proxy.tagDisplay)
        : proxy.tagDisplay;
    return (tag.isEmpty || tag == label) &&
        label != null &&
        (label.startsWith(personalServerPrefix) || label.startsWith(managedPersonalServerPrefix));
  }

  @override
  Widget build(BuildContext context) {
    if ((countryCode?.isEmpty ?? true) && _isPersonal) {
      return Icon(Icons.person_outline_rounded, semanticLabel: 'Личный сервер', size: size, color: color);
    }
    return IPCountryFlag(countryCode: countryCode, size: size);
  }
}
