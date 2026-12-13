import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:zeon/core/theme/app_theme.dart';
import 'package:zeon/core/theme/app_theme_mode.dart';
import 'package:zeon/features/button_appearance/data/button_appearance_provider.dart';
import 'package:zeon/features/button_appearance/widget/custom_vpn_button.dart';
import 'package:zeon/features/home/widget/connection_button.dart';
import 'package:zeon/features/home/widget/home_page.dart';
import 'package:zeon/features/home/widget/new_year/bauble.dart';
import 'package:zeon/features/home/widget/new_year/new_year_scene.dart';

import 'approved_interface_test.dart' as ui;

class _PersonalButton extends ButtonAppearanceNotifier {
  @override
  Future<ButtonAppearance> build() async => const ButtonAppearance(preset: ButtonPreset.kawaii);
}

class _FlakeCanvas extends TestRecordingCanvas {
  final dots = <double, Offset>{};
  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    if (radius < 2) dots[radius] = c;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    for (final entry in fonts.cast<Map<String, Object?>>()) {
      final loader = FontLoader(entry['family']! as String);
      for (final asset in (entry['fonts']! as List).cast<Map<String, Object?>>()) {
        loader.addFont(rootBundle.load(asset['asset']! as String));
      }
      await loader.load();
    }
    await baubleAppearance(rootBundle);
  });
  for (final (width, height, rail, scale) in [
    (393, 830, 0, 1.0),
    (320, 740, 0, 1.3),
    (360, 800, 0, 2.0),
    (768, 1024, 80, 1.0),
    (1200, 810, 240, 1.0),
    (1000, 450, 80, 1.0),
  ]) {
    testWidgets('Home uses the ornament and restores the saved button at $width x $height', (tester) async {
      final holiday = ValueNotifier(true);
      addTearDown(holiday.dispose);
      final page = ProviderScope(
        overrides: [buttonAppearanceProvider.overrideWith(_PersonalButton.new)],
        child: ValueListenableBuilder<bool>(
          valueListenable: holiday,
          builder: (context, active, child) => Theme(
            data: AppTheme(active ? AppThemeMode.newYear : AppThemeMode.dark, 'Montserrat').darkTheme(null),
            child: Row(
              children: [
                if (rail > 0)
                  SizedBox(
                    width: rail.toDouble(),
                    child: const ColoredBox(color: Color(0xff252730), child: SizedBox.expand()),
                  ),
                const Expanded(child: HomePage()),
              ],
            ),
          ),
        ),
      );
      await ui.pumpPage(tester, page, size: Size(width.toDouble(), height.toDouble()), scale: scale);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await tester.pump();
      final scene = find.byType(NewYearScene);
      expect(scene, findsOneWidget);
      expect(tester.getTopLeft(scene).dx, rail.toDouble());
      expect(find.descendant(of: scene, matching: find.byType(ClipRect)), findsOneWidget);
      final custom = find.byType(CustomVpnButton);
      final button = tester.widget<CustomVpnButton>(custom);
      expect(button.phase, ButtonPhase.connected);
      expect(button.appearance.complete, isTrue);
      expect(button.appearance.preset, ButtonPreset.custom);
      expect(button.onPressed, isNotNull);
      if (scale == 2.0) {
        expect(
          tester.getSize(find.byKey(const ValueKey('home_connected_ping_slot'))).height,
          greaterThanOrEqualTo(14 * scale),
        );
      }
      final center = tester.getCenter(custom);
      final hit = tester.hitTestOnBinding(center);
      expect(hit.path.any((target) => target.target == tester.renderObject(find.byType(MainVpnButtonView))), isTrue);
      await tester.runAsync(() async {
        await precacheImage(button.appearance.pictureFor(button.phase)!.image, tester.element(custom));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      await ui.capture(tester, 'new-year-home-$width');
      holiday.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(scene, findsNothing);
      expect(tester.widget<CustomVpnButton>(custom).appearance.preset, ButtonPreset.kawaii);
      expect(tester.getCenter(custom), center);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('snow descends, pauses off screen and respects reduced motion', (tester) async {
    const size = Size(393, 830);
    Future<void> show({bool reduce = false, bool active = true}) async {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: TickerMode(
            enabled: active,
            child: const Directionality(
              textDirection: TextDirection.ltr,
              child: NewYearScene(phase: ButtonPhase.idle, diameter: 230, compact: false),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Map<double, Offset> flakes() {
      final canvas = _FlakeCanvas();
      tester.widgetList<CustomPaint>(find.byType(CustomPaint)).last.painter!.paint(canvas, size);
      return canvas.dots;
    }

    await show();
    final first = flakes();
    await tester.pump(const Duration(milliseconds: 500));
    final second = flakes();
    final same = first.keys.toSet().intersection(second.keys.toSet());
    expect(same.length, greaterThan(30));
    for (final key in same) {
      expect(second[key]!.dy, greaterThan(first[key]!.dy));
    }
    for (final reduce in [true, false]) {
      await show(reduce: reduce, active: reduce);
      final paused = flakes();
      await tester.pump(const Duration(milliseconds: 500));
      expect(flakes(), paused);
    }
    await show();
    final resumed = flakes();
    await tester.pump(const Duration(milliseconds: 500));
    expect(flakes(), isNot(resumed));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
