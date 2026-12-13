import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:zeon/singbox/model/singbox_config_enum.dart";

void main() {
  test("Android exposes only VPN mode while Windows retains all modes", () {
    expect(ServiceMode.choicesForPlatform(isApple: false, isAndroid: true, isWindows: false, isLinux: false), [
      ServiceMode.tun,
    ]);
    expect(
      ServiceMode.choicesForPlatform(isApple: false, isAndroid: false, isWindows: true, isLinux: false),
      ServiceMode.values,
    );
  });

  test("Android uses the VPN service on phones and reserves the proxy for watches", () async {
    final manifest = await File("android/app/src/main/AndroidManifest.xml").readAsString();
    final settings = await File("android/app/src/main/kotlin/com/zeon/zeon/Settings.kt").readAsString();

    expect(manifest, isNot(contains(".bg.ProxyService")));
    expect(manifest, contains('android:name=".bg.VPNService"'));
    expect(manifest, contains('android:name=".bg.WatchProxyService" android:exported="false"'));
    expect(
      settings,
      contains(
        'val isWatch: Boolean get() = Application.packageManager.hasSystemFeature("android.hardware.type.watch")',
      ),
    );
    expect(
      settings.replaceAll(RegExp(r"\s+"), " "),
      contains(
        "fun serviceClass(): Class<*> = if (isWatch) com.zeon.zeon.bg.WatchProxyService::class.java else VPNService::class.java",
      ),
    );
    expect(settings, isNot(matches(RegExp(r"\bProxyService::class\.java"))));
  });
}
