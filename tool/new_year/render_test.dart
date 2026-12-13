// flutter test --no-pub tool/new_year/render_test.dart
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/button_appearance/widget/custom_vpn_button.dart';
import 'package:zeon/widgetbook/new_year/preview.dart';
import 'package:zeon/widgetbook/new_year/scene.dart';

void main() {
  testWidgets('Graphite winter studies render with the ZEON dial and respond to taps', (tester) async {
    final dir = Directory(Platform.environment['ZEON_PREVIEW_DIR'] ?? 'build/new_year')..createSync(recursive: true);
    final key = GlobalKey();
    final art = (await tester.runAsync(() async {
      final fonts = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
      for (final f in fonts.cast<Map<String, Object?>>()) {
        final loader = FontLoader(f['family']! as String);
        for (final asset in (f['fonts']! as List).cast<Map<String, Object?>>()) {
          loader.addFont(rootBundle.load(asset['asset']! as String));
        }
        await loader.load();
      }
      return Future.wait(WinterStyle.values.map(previewArt));
    }))!;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Future<void> show(Widget child, Size size, {double scale = 1, bool motion = false}) async {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: size, disableAnimations: !motion, textScaler: TextScaler.linear(scale)),
          child: RepaintBoundary(key: key, child: child),
        ),
      );
      await tester.runAsync(() async {
        for (final item in art) {
          for (final image in item.pictures.values) {
            await precacheImage(image.image, key.currentContext!);
          }
        }
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
    }

    Future<void> shot(String name, double scale) async {
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: scale);
        final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('${dir.path}/$name.png').writeAsBytes(png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
        image.dispose();
      });
    }

    await show(WinterContactSheet(art: art), const Size(1000, 920));
    await shot('buttons', 1.5);
    await show(
      ColoredBox(
        color: const Color(0xff080a0d),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          textDirection: TextDirection.ltr,
          children: [
            for (final style in WinterStyle.values)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    style.title,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      fontFamily: 'Unbounded',
                      fontWeight: FontWeight.w600,
                      fontSize: 22,
                      color: Color(0xffe1e7ed),
                    ),
                  ),
                  const SizedBox(height: 22),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(32),
                    child: SizedBox.fromSize(
                      size: phoneSize,
                      child: MediaQuery(
                        data: const MediaQueryData(size: phoneSize, disableAnimations: true),
                        child: WinterPreview(style: style, appearance: art[style.index], still: true),
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
      const Size(1275, 944),
    );
    await shot('compare', 1);
    for (final style in WinterStyle.values) {
      final screen = WinterPreview(
        key: ValueKey(style),
        style: style,
        appearance: art[style.index],
        initial: ButtonPhase.idle,
        still: true,
      );
      await show(screen, phoneSize);
      for (final phase in ButtonPhase.values) {
        final button = find.byType(CustomVpnButton);
        expect(tester.widget<CustomVpnButton>(button).phase, phase);
        await shot('${style.name}-${phase.name}', 2);
        await tester.tap(button);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
      }
      for (final size in const [Size(320, 740), Size(600, 884), Size(1200, 810), Size(1000, 450)]) {
        await show(WinterPreview(key: UniqueKey(), style: style, appearance: art[style.index], still: true), size);
        await shot('${style.name}-${size.width.toInt()}', 1);
      }
      for (final scale in [1.3, 2.0]) {
        await show(
          WinterPreview(key: UniqueKey(), style: style, appearance: art[style.index], still: true),
          const Size(320, 740),
          scale: scale,
        );
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    for (final create in [northPreview, cabinPreview, jewelPreview]) {
      await show(create(), phoneSize);
      final button = find.byType(CustomVpnButton);
      expect(tester.widget<CustomVpnButton>(button).phase, ButtonPhase.connected);
      await tester.tap(button);
      await tester.pump();
      expect(tester.widget<CustomVpnButton>(button).phase, ButtonPhase.idle);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    await show(statesPreview(), const Size(1000, 920));
    expect(find.byType(CustomVpnButton), findsNWidgets(9));
    if (Platform.environment['ZEON_PREVIEW_FRAMES'] == '1') {
      Directory('${dir.path}/frames').createSync(recursive: true);
      await show(
        WinterPreview(style: WinterStyle.jewel, appearance: art[WinterStyle.jewel.index], initial: ButtonPhase.idle),
        phoneSize,
        motion: true,
      );
      for (var frame = 0; frame < 180; frame++) {
        if (frame == 38 || frame == 87) {
          await tester.tap(find.byType(CustomVpnButton));
          await tester.pump();
        }
        await tester.pump(const Duration(microseconds: 33333));
        await shot('frames/frame$frame', 2);
      }
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
