import 'dart:convert';

const personalProfileName = 'Личный профиль';
const personalServerPrefix = 'Личный · ';
const personalServerSuffix = ' §personal';
String personalServerTag(String name) => '$personalServerPrefix$name$personalServerSuffix';
const managedPersonalServerPrefix = 'Личный ZEON · ';
String managedPersonalServerTag(String name, String id) => '$managedPersonalServerPrefix$name §service:$id';
bool isManagedPersonalServerTag(String tag) =>
    tag.startsWith(managedPersonalServerPrefix) && tag.contains(' §service:');
bool isPersonalServerTag(String tag) =>
    (tag.startsWith(personalServerPrefix) && tag.endsWith(personalServerSuffix)) || isManagedPersonalServerTag(tag);

typedef PersonalBundle = ({List<String> sources, List<Map<String, dynamic>> outbounds});
typedef ManagedPersonalScope = ({int userId, String deviceId, String profileId});
typedef ManagedPersonalBundle = ({String revision, List<Map<String, dynamic>> outbounds});
typedef ManagedPersonalServer = ({String name, String host, int port, String protocol, String tag});

String withPersonalServers(String base, List<Map<String, dynamic>> personal) {
  if (personal.isEmpty) return base;
  final config = jsonDecode(base) as Map<String, dynamic>;
  final outbounds = config['outbounds'] as List? ?? [];
  final occupied = {
    for (final node in [...outbounds, ...?config['endpoints'] as List?].whereType<Map>())
      if (node['tag'] is String) (node['tag'] as String).trim().toLowerCase(),
  };
  // Existing names always win. Never replace an operator's outbound or rules.
  for (final node in personal) {
    final label = node['tag'] as String;
    var tag = label;
    for (var n = 2; !occupied.add(tag.toLowerCase()); n++) {
      tag = '${label.split('§').first.trim()} ($n) ${label.substring(label.indexOf('§'))}';
    }
    outbounds.add({...node, 'tag': tag});
  }
  config['outbounds'] = outbounds;
  return jsonEncode(config);
}
