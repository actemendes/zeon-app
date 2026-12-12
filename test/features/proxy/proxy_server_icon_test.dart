import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/features/profile/personal/personal_profile.dart';
import 'package:zeon/features/proxy/active/ip_widget.dart';
import 'package:zeon/features/proxy/widget/proxy_tile.dart';
import 'package:zeon/singbox/model/singbox_config_enum.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

void main() {
  Future<void> pumpServer(WidgetTester tester, String tag, {String? country}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [translationsProvider.overrideWith((ref) => TranslationsEn())],
        child: MaterialApp(
          home: Scaffold(
            body: ProxyTile(
              OutboundInfo(tag: tag, tagDisplay: tag.split('§').first.trim()),
              selected: true,
              isActive: true,
              countryCode: country,
              ipv6Mode: IPv6Mode.disable,
              onTap: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a personal server without a country uses a labeled person icon', (tester) async {
    await pumpServer(tester, personalServerTag('Home'));
    final icon = tester.widget<Icon>(find.byIcon(Icons.person_outline_rounded));
    expect(icon.semanticLabel, 'Личный сервер');
    expect(icon.size, 34);
    expect(find.byIcon(FluentIcons.question_circle_20_regular), findsNothing);
  });

  testWidgets('the personal icon never replaces a country flag', (tester) async {
    await pumpServer(tester, personalServerTag('Home'), country: 'FR');
    expect(tester.widget<IPCountryFlag>(find.byType(IPCountryFlag)).countryCode, 'FR');
    expect(find.byIcon(Icons.person_outline_rounded), findsNothing);
  });

  testWidgets('a managed server keeps its original fallback even with a similar label', (tester) async {
    await pumpServer(tester, '${personalServerPrefix}Home § 0');
    expect(find.byIcon(FluentIcons.question_circle_20_regular), findsOneWidget);
  });
}
