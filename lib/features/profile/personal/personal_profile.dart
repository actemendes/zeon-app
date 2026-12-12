import 'dart:convert';

const personalProfileName = 'Личный профиль';
const personalServerPrefix = 'Личный · ';
const personalServerSuffix = ' §personal';
String personalServerTag(String name) => '$personalServerPrefix$name$personalServerSuffix';
bool isPersonalServerTag(String tag) => tag.startsWith(personalServerPrefix) && tag.endsWith(personalServerSuffix);

typedef PersonalBundle = ({List<String> sources, List<Map<String, dynamic>> outbounds});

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
      tag = '${label.split('§').first.trim()} ($n)$personalServerSuffix';
    }
    outbounds.add({...node, 'tag': tag});
  }
  config['outbounds'] = outbounds;
  return jsonEncode(config);
}
