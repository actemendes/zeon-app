const legacyZeonProfileHost = "130.49.151.173";
const canonicalZeonProfileHost = "api.zeon-vps.online";

/// External providers negotiate the subscription format using User-Agent.
/// Advertising ClashMeta as well as sing-box can select a Clash YAML document,
/// which is not an input format of the embedded core.
String? subscriptionUserAgent(String url, String defaultAgent, {required bool android, required bool useXray}) {
  final uri = Uri.tryParse(url.trim());
  final host = uri?.host.toLowerCase();
  var agent = useXray ? defaultAgent.replaceFirst("ZEON/", "ZEONX/") : defaultAgent;
  if (android &&
      uri?.scheme == "https" &&
      host != null &&
      host.isNotEmpty &&
      host != legacyZeonProfileHost &&
      !const [
        "zeon-vps.online",
        "zeon-vps.link",
        "ok24-server.com",
      ].any((domain) => host == domain || host.endsWith('.$domain'))) {
    agent = agent.replaceFirst(' like ClashMeta v2ray sing-box', ' sing-box');
  }
  return agent == defaultAgent ? null : agent;
}

/// Migrates only ZEON's known pre-domain profile origin.
///
/// URI replacement preserves the original scheme, explicit port, path, query,
/// and fragment. Invalid/relative URLs retain the existing trimmed-input
/// contract and are left unchanged.
String canonicalizeZeonProfileUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.toLowerCase() != legacyZeonProfileHost) {
    return trimmed;
  }
  return uri.replace(host: canonicalZeonProfileHost).toString();
}

String enforceZeonSingBoxSubscriptionUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !(uri.scheme == "http" || uri.scheme == "https")) {
    return trimmed;
  }

  final path = uri.path.toLowerCase();
  if (!path.startsWith("/.netlify/functions/subscription/")) {
    return trimmed;
  }

  final query = Map<String, String>.from(uri.queryParameters)
    ..["format"] = "sing-box"
    ..["client"] = "zeon";
  return uri.replace(queryParameters: query).toString();
}
