import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:zeon/core/device/android_tv_provider.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/core/ui/ui_names.dart';
import 'package:zeon/features/profile/model/profile_entity.dart';
import 'package:zeon/features/profile/notifier/active_profile_notifier.dart';
import 'package:zeon/features/profile/overview/profile_menu_page.dart';
import 'package:zeon/features/profile/overview/profiles_notifier.dart';
import 'package:zeon/gen/translations_ru.g.dart';

class MockUrlLauncher extends Fake with MockPlatformInterfaceMixin implements UrlLauncherPlatform {
  String? lastLaunchedUrl;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    lastLaunchedUrl = url;
    return true;
  }
}

class FakeActiveProfile extends ActiveProfile {
  FakeActiveProfile(this._profile);

  final ProfileEntity? _profile;

  @override
  Stream<ProfileEntity?> build() => Stream.value(_profile);
}

class FakeProfilesNotifier extends ProfilesNotifier {
  @override
  Stream<List<ProfileEntity>> build() => Stream.value([]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockUrlLauncher mockLauncher;

  setUp(() {
    mockLauncher = MockUrlLauncher();
    UrlLauncherPlatform.instance = mockLauncher;
  });

  testWidgets('ProfileMenuPage displays manage profile button and opens URL with #profile anchor', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final testProfile = ProfileEntity.remote(
      id: 'test-profile-1',
      active: true,
      name: 'Test Profile',
      url: 'https://zeon-vps.link/open/987654321',
      lastUpdate: DateTime.now(),
      subInfo: SubscriptionInfo(
        upload: 100,
        download: 200,
        total: 10000,
        expire: DateTime.now().add(const Duration(days: 30)),
      ),
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((ref) => prefs),
        translationsProvider.overrideWith((ref) => TranslationsRu()),
        activeProfileProvider.overrideWith(() => FakeActiveProfile(testProfile)),
        profilesNotifierProvider.overrideWith(FakeProfilesNotifier.new),
        androidTvProvider.overrideWith((ref) => Future.value(false)),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(splashFactory: InkRipple.splashFactory),
          home: const ProfileMenuPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final manageButton = find.byKey(const ValueKey(UiNames.buttonProfileManage));
    expect(manageButton, findsOneWidget);
    expect(find.text('Управление профилем'), findsOneWidget);

    await tester.tap(manageButton);
    await tester.pumpAndSettle();

    expect(mockLauncher.lastLaunchedUrl, 'https://zeon-vps.link/open/987654321#profile');
  });

  testWidgets('ProfileMenuPage opens fallback URL with #profile anchor when non-open URL is active', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final testProfile = ProfileEntity.remote(
      id: 'test-profile-2',
      active: true,
      name: 'Custom Profile',
      url: 'https://custom-server.com/client/profile/123',
      lastUpdate: DateTime.now(),
      subInfo: SubscriptionInfo(
        upload: 100,
        download: 200,
        total: 10000,
        expire: DateTime.now().add(const Duration(days: 30)),
      ),
    );

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((ref) => prefs),
        translationsProvider.overrideWith((ref) => TranslationsRu()),
        activeProfileProvider.overrideWith(() => FakeActiveProfile(testProfile)),
        profilesNotifierProvider.overrideWith(FakeProfilesNotifier.new),
        androidTvProvider.overrideWith((ref) => Future.value(false)),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData(splashFactory: InkRipple.splashFactory),
          home: const ProfileMenuPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final manageButton = find.byKey(const ValueKey(UiNames.buttonProfileManage));
    expect(manageButton, findsOneWidget);

    await tester.tap(manageButton);
    await tester.pumpAndSettle();

    expect(mockLauncher.lastLaunchedUrl, 'https://custom-server.com/client/profile/123#profile');
  });
}
