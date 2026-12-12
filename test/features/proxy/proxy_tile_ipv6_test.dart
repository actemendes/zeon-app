import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/features/proxy/widget/proxy_tile.dart';
import 'package:zeon/singbox/model/singbox_config_enum.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

void main() {
  Future<void> pumpTile(
    WidgetTester tester, {
    required IPv6Mode mode,
    required String status,
    String? pingStatus,
    Locale locale = const Locale('en'),
    VoidCallback? onTap,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [translationsProvider.overrideWith((ref) => TranslationsEn())],
        child: MaterialApp(
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('ru')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(
            body: SizedBox(
              width: 400,
              child: ProxyTile(
                OutboundInfo(
                  tag: 'node',
                  tagDisplay: 'Node',
                  ipv6Status: status,
                  urlTestDelay: 123,
                  urlTestStatus: pingStatus,
                ),
                selected: false,
                isActive: false,
                countryCode: 'US',
                ipv6Status: status,
                ipv6StatusText: 'IPv6 $status',
                ipv6Mode: mode,
                onTap: onTap,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  BoxDecoration? flagDecoration(WidgetTester tester) {
    final frame = tester.widget<Container>(find.byKey(const ValueKey('proxy-ipv6-flag-frame')));
    return frame.decoration as BoxDecoration?;
  }

  for (final (language, message) in [
    ('en', 'Internet access is available. ZEON did not respond.'),
    ('ru', 'Интернет доступен. Сервис ZEON не ответил.'),
  ]) {
    testWidgets('internet-only ping explains the warning without changing selection ($language)', (tester) async {
      var selections = 0;
      await pumpTile(
        tester,
        mode: IPv6Mode.disable,
        status: 'not_tested',
        pingStatus: 'internet_only',
        locale: Locale(language),
        onTap: () => selections++,
      );
      expect(find.text('123 ms'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsNothing);
      expect(find.byTooltip(message), findsOneWidget);
      await tester.tap(find.byIcon(Icons.warning_amber_rounded));
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
      expect(selections, 0);
      await tester.tap(find.byType(ProxyTile));
      await tester.pumpAndSettle();
      expect(selections, 1);
    });
  }

  testWidgets('internet-only ping does not override an IPv6-only failure', (tester) async {
    await pumpTile(tester, mode: IPv6Mode.only, status: 'unavailable', pingStatus: 'internet_only');
    expect(find.byKey(const ValueKey('proxy-ipv6-unavailable-cross')), findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(find.text('123 ms'), findsNothing);
  });

  for (final mode in IPv6Mode.values) {
    testWidgets('${mode.key}: supported retains the green status frame only when IPv6 is enabled', (tester) async {
      await pumpTile(tester, mode: mode, status: 'supported');

      final border = flagDecoration(tester)?.border as Border?;
      if (mode == IPv6Mode.disable) {
        expect(border, isNull);
      } else {
        expect(border?.top.width, 2);
        expect(border?.top.color, const Color(0xFF3CE74F));
      }
      expect(find.byKey(const ValueKey('proxy-ping')), findsOneWidget);
      expect(find.byKey(const ValueKey('proxy-ipv6-unavailable-cross')), findsNothing);
    });

    testWidgets('${mode.key}: not tested has no outline and keeps ping', (tester) async {
      await pumpTile(tester, mode: mode, status: 'not_tested');

      expect(flagDecoration(tester)?.border, isNull);
      expect(find.byKey(const ValueKey('proxy-ping')), findsOneWidget);
      expect(find.byKey(const ValueKey('proxy-ipv6-unavailable-cross')), findsNothing);
    });
  }

  testWidgets('ipv6_only: unavailable has no outline and replaces ping with a cross', (tester) async {
    await pumpTile(tester, mode: IPv6Mode.only, status: 'unavailable');

    expect(flagDecoration(tester)?.border, isNull);
    expect(find.byKey(const ValueKey('proxy-ping')), findsNothing);
    expect(find.byKey(const ValueKey('proxy-ipv6-unavailable-cross')), findsOneWidget);
  });

  for (final mode in [IPv6Mode.enable, IPv6Mode.prefer]) {
    testWidgets('${mode.key}: unavailable has no outline and keeps ping', (tester) async {
      await pumpTile(tester, mode: mode, status: 'unavailable');

      expect(flagDecoration(tester)?.border, isNull);
      expect(find.byKey(const ValueKey('proxy-ping')), findsOneWidget);
      expect(find.byKey(const ValueKey('proxy-ipv6-unavailable-cross')), findsNothing);
    });
  }

  testWidgets('ipv4_only never exposes IPv6 decoration or status semantics', (tester) async {
    await pumpTile(tester, mode: IPv6Mode.disable, status: 'unavailable');

    expect(flagDecoration(tester)?.border, isNull);
    expect(find.byKey(const ValueKey('proxy-ping')), findsOneWidget);
    expect(find.bySemanticsLabel('IPv6 unavailable'), findsNothing);
  });
}
