import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zeon/features/button_appearance/button_appearance.dart';

/// Artwork for the three faces of the custom button, on a 240 × 240 canvas.
/// Geometry and snowfall stay still when the lights change.
void drawCabin(Canvas canvas, ButtonPhase phase) {
  final random = math.Random(2027);
  final night = phase == ButtonPhase.connected;
  final lighting = switch (phase) {
    ButtonPhase.idle => .14,
    ButtonPhase.connecting => .56,
    ButtonPhase.connected => 1.0,
  };
  const white = 0xfff2faff;
  const gold = 0xffffc05a;
  const cream = 0xfffff3bd;
  const timber = 0xff281d2d;
  Color ink(int argb, [double opacity = 1]) => Color(argb).withValues(alpha: opacity);
  Paint paint(int argb, [double opacity = 1]) => Paint()..color = ink(argb, opacity);

  void line(double x, double y, double u, double v, double width, int argb, [double opacity = 1]) {
    canvas.drawLine(
      Offset(x, y),
      Offset(u, v),
      paint(argb, opacity)
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round,
    );
  }

  void dot(double x, double y, double radius, int argb, [double opacity = 1]) =>
      canvas.drawCircle(Offset(x, y), radius, paint(argb, opacity));

  Path shape(List<double> coords) {
    final path = Path()..moveTo(coords[0], coords[1]);
    for (var i = 2; i < coords.length; i += 2) {
      path.lineTo(coords[i], coords[i + 1]);
    }
    return path..close();
  }

  void fade(Path path, List<int> colors) {
    final gradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [for (final color in colors) ink(color)],
    );
    canvas.drawPath(path, Paint()..shader = gradient.createShader(path.getBounds()));
  }

  void glow(double x, double y, double rx, double ry, int argb, double intensity) {
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(rx, ry);
    final gradient = RadialGradient(colors: [ink(argb, intensity), ink(argb, intensity * .32), ink(argb, 0)]);
    canvas.drawCircle(Offset.zero, 1, Paint()..shader = gradient.createShader(const Rect.fromLTRB(-1, -1, 1, 1)));
    canvas.restore();
  }

  void sparkle(double x, double y, double size, int color) {
    glow(x, y, size * 2, size * 2, color, .38);
    final d = size * .18;
    canvas.drawPath(
      shape([
        x,
        y - size,
        x + d,
        y - d,
        x + size * .8,
        y,
        x + d,
        y + d,
        x,
        y + size,
        x - d,
        y + d,
        x - size * .8,
        y,
        x - d,
        y - d,
      ]),
      paint(color),
    );
  }

  void bulb(double x, double y, bool on, {int color = gold}) {
    if (on) {
      glow(x, y, 6.6, 6.6, color, .7);
      dot(x, y, 1.38, color);
      dot(x, y, .85, cream);
    } else {
      dot(x, y, 1.12, 0xffb3def9, .68);
    }
  }

  // The branch tips sweep upwards, leaving darker pockets between snow shelves.
  void fir(double x, double y, double height, int shade, {bool snowy = false, bool decorated = false}) {
    canvas.save();
    canvas.translate(x, y - height);
    canvas.scale(height / 100);
    final n = snowy ? 8 : 5;
    for (var i = n - 1; i >= 0; i--) {
      final level = i / n;
      final top = 78 * level;
      final bottom = top + (snowy ? 25 : 33) + level * 5;
      final radius = 7 + level * 23;
      for (final sign in [-1.0, 1.0]) {
        canvas.save();
        canvas.scale(sign, 1);
        final w = radius * (.87 + random.nextDouble() * .24);
        final branch = Path()
          ..moveTo(-.5, top)
          ..quadraticBezierTo(w * .3, bottom - 8, w, bottom - 4)
          ..lineTo(w * .65, bottom - 4)
          ..lineTo(w * .87, bottom)
          ..quadraticBezierTo(w * .35, bottom - 2, -.5, bottom - 8)
          ..close();
        canvas.drawPath(branch, paint(shade));
        if (snowy) {
          final snow = Path()
            ..moveTo(0, top - 1)
            ..quadraticBezierTo(w * .35, bottom - 10, w, bottom - 4)
            ..quadraticBezierTo(w * .91, bottom - 1, w * .68, bottom - 4)
            ..quadraticBezierTo(w * .54, bottom - 3, w * .4, bottom - 7)
            ..lineTo(0, bottom - 11)
            ..close();
          canvas.drawPath(snow, paint(sign > 0 ? 0xff769ccc : 0xffd4eeff, decorated ? .5 : .88));
        }
        canvas.restore();
      }
    }
    if (decorated) {
      for (var i = 0; i < 4; i++) {
        final radius = 5.5 + i * 4.4;
        for (var j = 0; j <= i + 2; j++) {
          final t = j / (i + 2);
          bulb(
            (2 * t - 1) * radius,
            23 + i * 18 + math.sin(t * math.pi) * 4 + t * 4,
            night || phase == ButtonPhase.connecting && j.isEven,
            color: (j + i) % 3 == 1 ? 0xffff7055 : gold,
          );
        }
      }
      sparkle(0, 0, 8, night ? cream : white);
    }
    canvas.restore();
  }

  // Sky, moon and distant ridges.
  fade(
    Path()..addRect(const Rect.fromLTWH(0, 0, 240, 240)),
    night ? [0xff071333, 0xff1b4470, 0xffc68588, 0xff263960] : [0xff081c39, 0xff325e8f, 0xff95bfdb, 0xff24345b],
  );
  glow(66, 46, 41, 41, 0xffffe6ad, .48);
  dot(66, 46, 12.7, night ? cream : white);
  for (var i = 0; i < 74; i++) {
    dot(random.nextDouble() * 240, random.nextDouble() * 115, .3 + random.nextDouble() * .56, white, .68);
  }
  sparkle(118, 26, 3.9, white);
  sparkle(89, 62, 2.5, white);
  sparkle(185, 58, 4, cream);
  fade(
    shape([0, 100, 26, 80, 46, 93, 80, 76, 104, 101, 152, 94, 183, 78, 207, 96, 228, 85, 240, 98, 240, 156, 0, 156]),
    [0xff7897bc, 0xff284664],
  );
  for (final i in [0, 1]) {
    for (double x = -8; x < 252; x += 5 + random.nextDouble() * 6) {
      final h = 24 + random.nextDouble() * 32 + (x - 120).abs() * .2 + i * 10;
      fir(x, 144 + i * 12, h, i == 0 ? 0xff315578 : 0xff173b55);
    }
  }
  fir(27, 159, 99, 0xff12314b, snowy: true);
  fir(206, 152, 86, 0xff163454, snowy: true);
  fade(
    Path()
      ..moveTo(0, 142)
      ..quadraticBezierTo(105, 158, 240, 137)
      ..lineTo(240, 240)
      ..lineTo(0, 240)
      ..close(),
    [0xffd6efff, 0xff769bd5, 0xff294c82],
  );
  glow(123, 175, 112, 24, 0xff0d1e41, .9);

  // A-frame chalet. The roof recedes to the right behind the gable.
  final smoke = Path()
    ..moveTo(151, 72)
    ..cubicTo(133, 57, 178, 51, 148, 39)
    ..cubicTo(122, 27, 145, 13, 164, 14)
    ..cubicTo(144, 16, 140, 28, 158, 34)
    ..cubicTo(187, 47, 147, 58, 156, 72)
    ..close();
  canvas.drawPath(smoke, paint(white, .08 + lighting * .14));
  fade(shape([111, 66, 151, 80, 211, 155, 211, 166, 167, 175, 111, 160]), [0xff793f34, timber]);
  fade(shape([106, 58, 150, 76, 216, 154, 169, 166]), [0xffbfdfff, 0xff507caa, 0xff28466d]);
  for (var i = 0; i < 6; i++) {
    final a = i * 6.6;
    line(109 + a, 62 + i * 2.6, 167 + a, 159 - i * 1.5, 1.2, white, .21);
  }
  canvas.drawPath(shape([145, 64, 158, 64, 158, 92, 145, 87]), paint(timber));
  line(154, 67, 154, 86, 4, 0xff91534b);
  line(144, 64, 159, 64, 4, 0xff182d42);
  line(143, 61, 160, 61, 4, 0xffd8edff);
  fade(shape([106, 59, 169, 167, 169, 175, 46, 175, 46, 163]), [0xff272137, 0xff975032, 0xff63322b]);
  for (var y = 90.0; y < 175; y += 5) {
    final d = math.min(60.0, (y - 60) * .6);
    line(106 - d, y, 106 + d, y, 1.35, timber, .6);
  }
  glow(106, 137, 62, 65, 0xffff832d, lighting * .78);
  final lit = night ? [0xffff9445, 0xffffeda7, 0xffffb13b] : [0xff24446b, 0xff6688af, 0xff284263];
  final loft = shape([106, 86, 82, 129, 130, 129]);
  fade(loft, lit);
  canvas.drawPath(
    loft,
    paint(timber)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3,
  );
  line(106, 88, 106, 130, 3, timber);
  line(93, 111, 119, 111, 2, timber);
  line(75, 132, 137, 132, 3, timber);
  for (final x in [77.0, 106.0, 135.0]) {
    final door = x == 106;
    final pane = Rect.fromCenter(center: Offset(x, door ? 154 : 151), width: 20, height: door ? 36 : 27);
    canvas.drawRect(pane.inflate(2.2), paint(timber));
    final on = night || phase == ButtonPhase.connecting && x != 135;
    fade(Path()..addRect(pane), on ? [0xffed6924, 0xffffe891, 0xffffbc55] : (door ? [0xffbf6d45, 0xffffc776] : lit));
    if (!door) line(x, 138, x, 164, 1.9, timber);
    line(x - 10, 147, x + 10, 147, 1.7, timber);
    if (door) {
      line(98, 166, 114, 166, 9, 0xff7d3827);
      dot(112, 159, 1.25, cream);
    } else {
      line(x - 12, 166, x + 12, 166, 2.6, 0xffbedfff);
    }
  }
  for (final dir in [-1.0, 1.0]) {
    final end = 106 + dir * 66;
    line(106, 61, end, 169, 12, timber);
    line(106, 55, end, 163, 9, 0xff9abbe0);
    line(106, 53, end, 161, 6, white);
    for (var i = 1; i < 11; i++) {
      final x = 106 + dir * i * 5.9;
      final y = 64 + i * 9.7;
      bulb(x, y, night || phase == ButtonPhase.connecting && i < 6);
    }
  }
  line(52, 174, 158, 174, 5, timber);
  line(53, 171, 158, 171, 3.8, 0xffdbeaff);
  line(89, 176, 123, 176, 3.6, 0xffaab3da);
  line(86, 180, 126, 180, 3.3, white);

  // Snowbanks, a pool of light from the door and the decorated tree.
  fade(
    Path()
      ..moveTo(0, 168)
      ..quadraticBezierTo(68, 183, 130, 183)
      ..quadraticBezierTo(190, 177, 240, 169)
      ..lineTo(240, 250)
      ..lineTo(0, 250)
      ..close(),
    [0xffb7d7ff, 0xff6188bc, 0xff243e69],
  );
  final path = Path()
    ..moveTo(96, 181)
    ..cubicTo(183, 209, 48, 205, 58, 242)
    ..lineTo(122, 242)
    ..cubicTo(103, 216, 195, 203, 116, 181)
    ..close();
  fade(path, night ? [0xffffe398, 0xffefae7b, 0xff9280a6, 0xff344668] : [0xffcfe9ff, 0xff9cb5d9, 0xff466699]);
  glow(107, 180, 60, 24, gold, lighting * .83);
  glow(108, 138, 44, 43, gold, lighting * .26);
  fir(49, 185, 74, 0xff0c2a43, snowy: true);
  fir(23, 193, 98, 0xff0a2039, snowy: true);
  glow(181, 183, 44, 11, 0xff172953, .83);
  fir(182, 185, 96, 0xff062e35, snowy: true, decorated: true);
  glow(181, 177, 40, 10, gold, lighting * .51);
  fir(219, 184, 61, 0xff143453, snowy: true);
  fir(36, 229, 73, 0xff081e34, snowy: true);
  fir(209, 231, 74, 0xff0b1f34, snowy: true);
  for (var i = 0; i < 80; i++) {
    final x = random.nextDouble() * 240;
    final y = random.nextDouble() * 240;
    if (x > 68 && x < 146 && y > 88 && y < 175) continue;
    dot(x, y, .38 + random.nextDouble() * 1.1, white, .45 + random.nextDouble() * .5);
  }
}
