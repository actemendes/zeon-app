import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/profile/data/subscription_url_policy.dart';

void main() {
  test('Android external subscriptions request sing-box without advertising Clash YAML', () {
    const agent = 'ZEON/1.7.0 (android) like ClashMeta v2ray sing-box';
    String? requestAgent(String url, {bool android = true, bool xray = false}) =>
        subscriptionUserAgent(url, agent, android: android, useXray: xray);
    const external = 'https://provider.example/sub/test';
    expect(requestAgent(external), 'ZEON/1.7.0 (android) sing-box');
    expect(requestAgent(external, xray: true), 'ZEONX/1.7.0 (android) sing-box');
    expect(requestAgent(external, android: false), isNull);
    expect(requestAgent('https://zeon-vps.link.example/open/test'), 'ZEON/1.7.0 (android) sing-box');
    for (final host in ['api.zeon-vps.online', 'zeon-vps.link', 'ok24-server.com', legacyZeonProfileHost]) {
      expect(requestAgent('https://$host/open/test'), isNull);
      expect(requestAgent('https://$host/open/test', xray: true), agent.replaceFirst('ZEON/', 'ZEONX/'));
    }
  });

  group("canonicalizeZeonProfileUrl", () {
    test("migrates only the exact legacy IPv4 host", () {
      expect(
        canonicalizeZeonProfileUrl("https://130.49.151.173/subscription"),
        "https://api.zeon-vps.online/subscription",
      );
    });

    test("preserves path and query", () {
      expect(
        canonicalizeZeonProfileUrl("https://130.49.151.173/api/profile?id=123&x=abc"),
        "https://api.zeon-vps.online/api/profile?id=123&x=abc",
      );
    });

    test("preserves fragment", () {
      expect(
        canonicalizeZeonProfileUrl("https://130.49.151.173/a/b#selected"),
        "https://api.zeon-vps.online/a/b#selected",
      );
    });

    test("preserves HTTPS and an explicit port", () {
      expect(canonicalizeZeonProfileUrl("https://130.49.151.173:8443/a"), "https://api.zeon-vps.online:8443/a");
    });

    test("leaves the canonical domain unchanged", () {
      const source = "https://api.zeon-vps.online/subscription";
      expect(canonicalizeZeonProfileUrl(source), source);
    });

    test("leaves an unrelated IPv4 host unchanged", () {
      const source = "https://1.2.3.4/sub";
      expect(canonicalizeZeonProfileUrl(source), source);
    });

    test("leaves a nearby IPv4 host unchanged", () {
      const source = "https://130.49.151.174/sub";
      expect(canonicalizeZeonProfileUrl(source), source);
    });

    test("leaves an unrelated domain unchanged", () {
      const source = "https://example.com/sub";
      expect(canonicalizeZeonProfileUrl(source), source);
    });

    test("does not match a textual hostname suffix", () {
      const source = "https://130.49.151.173.example.com/sub";
      expect(canonicalizeZeonProfileUrl(source), source);
    });

    test("returns trimmed invalid input without throwing", () {
      expect(canonicalizeZeonProfileUrl("  not a URL  "), "not a URL");
    });
  });

  test("OK24 subscription URL explicitly requests ZEON sing-box format", () {
    final result = enforceZeonSingBoxSubscriptionUrl(
      "https://example.com/.netlify/functions/subscription/fixture-id?platform=android&format=xray",
    );
    final uri = Uri.parse(result);

    expect(uri.queryParameters["platform"], "android");
    expect(uri.queryParameters["format"], "sing-box");
    expect(uri.queryParameters["client"], "zeon");
  });

  test("third-party subscription URL is not modified", () {
    const source = "https://provider.example/subscription/fixture-id?format=clash";
    expect(enforceZeonSingBoxSubscriptionUrl(source), source);
  });
}
