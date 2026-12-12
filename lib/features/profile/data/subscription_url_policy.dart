const legacyZeonProfileHost = "130.49.151.173";
const canonicalZeonProfileHost = "api.zeon-vps.online";

final _zeonSubscriptionHosts = <String>{
  canonicalZeonProfileHost,
  legacyZeonProfileHost,
  "zeon-vps.link",
  "ok24-server.com",
  "www.ok24-server.com",
  if (Uri.tryParse(const String.fromEnvironment("mobile_api_base_url"))?.host case final host? when host.isNotEmpty)
    host,
};

/// Identifies saved ZEON subscriptions for account UI, independent of the
/// display name, expiry, URL fragment, and any provider-supplied metadata.
bool isZeonSubscriptionUrl(String? rawUrl) {
  final uri = Uri.tryParse(rawUrl?.trim() ?? "");
  return uri != null &&
      (uri.scheme == "https" || uri.scheme == "http") &&
      uri.userInfo.isEmpty &&
      _zeonSubscriptionHosts.contains(uri.host);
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
