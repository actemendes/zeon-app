import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:zeon/features/button_appearance/button_appearance.dart';

/// A 240-unit dial face. The app places its own mark over the dark centre.
void drawAurora(Canvas canvas, ButtonPhase phase) {
  final energy = switch (phase) {
    ButtonPhase.idle => 0.0,
    ButtonPhase.connecting => .55,
    ButtonPhase.connected => 1.0,
  };
  final mint = Color.lerp(const Color(0xFF87CFFF), const Color(0xFF51FFA7), energy)!;
  final cyan = Color.lerp(const Color(0xFF728AF4), const Color(0xFF00EED5), energy)!;
  const frame = Rect.fromLTWH(0, 0, 240, 240);
  const shore = 174.0;
  final rand = math.Random(2027);
  final ink = Paint();
  canvas.save();
  canvas.clipRect(frame);
  canvas.drawRect(
    frame,
    Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          const Color(0xFF060D25),
          const Color(0xFF13244D),
          Color.lerp(const Color(0xFF25457E), const Color(0xFF103D53), energy)!,
          Color.lerp(const Color(0xFF84C8FB), const Color(0xFF74DCCE), energy)!,
        ],
        stops: const [0, .34, .52, .71],
      ).createShader(frame),
  );

  void glow(double x, double y, double radius, Color color) {
    final bounds = Rect.fromCircle(center: Offset(x, y), radius: radius);
    canvas.drawOval(bounds, Paint()..shader = RadialGradient(colors: [color, color.withAlpha(0)]).createShader(bounds));
  }

  glow(73, 35, 86, cyan.withValues(alpha: .25 + .25 * energy));
  glow(178, 43, 84, const Color(0x524643B3));
  glow(27, 117, 55, mint.withValues(alpha: .18 + .14 * energy));
  glow(122, 157, 88, const Color(0x6043AFD0));

  // Two folded curtains. Their ridges and stars stay still across phases.
  final rear = Path()
    ..moveTo(-16, 70)
    ..cubicTo(56, 115, 106, -8, 160, 32)
    ..cubicTo(185, 53, 207, 47, 256, 30);
  final front = Path()
    ..moveTo(-8, 123)
    ..cubicTo(20, 111, 52, 95, 66, 68)
    ..cubicTo(73, 54, 56, 53, 81, 48)
    ..cubicTo(106, 43, 121, 68, 154, 66)
    ..cubicTo(183, 64, 198, 48, 175, 51)
    ..cubicTo(153, 54, 196, 30, 223, 79)
    ..quadraticBezierTo(239, 102, 254, 103);
  _curtain(canvas, rear, const Color(0xFFA692FF), cyan, .24 + .2 * energy);
  _curtain(canvas, front, mint, cyan, .57 + .43 * energy);
  glow(120, 104, 88, const Color(0xD507122F));

  for (var i = 0; i < 390; i++) {
    final p = Offset(rand.nextDouble() * 240, rand.nextDouble() * 147);
    final r = rand.nextDouble();
    final power = r * r * r * r;
    final star = Color.lerp(const Color(0xFF91CCFF), Colors.white, r)!;
    if (i % 23 == 0) {
      glow(p.dx, p.dy, 6, const Color(0x45CBF4FF));
      canvas.drawLine(
        p - const Offset(0, 2.6),
        p + const Offset(0, 2.6),
        Paint()
          ..color = const Color(0x99F0FFFF)
          ..strokeWidth = .45,
      );
      canvas.drawLine(
        p - const Offset(1.6, 0),
        p + const Offset(1.6, 0),
        Paint()
          ..color = const Color(0x99F0FFFF)
          ..strokeWidth = .45,
      );
    }
    canvas.drawCircle(p, .18 + .54 * power, ink..color = star.withValues(alpha: .3 + .7 * r));
  }

  void range() {
    final ice = Color.lerp(const Color(0xFFB0D8FF), const Color(0xFFB2FAEB), energy)!;
    // The distant saddle stays below the mark.
    for (final peak in const [(73, 136, 46), (110, 146, 37), (138, 138, 44), (151, 132, 32)]) {
      _peak(canvas, peak.$1.toDouble(), peak.$2.toDouble(), peak.$3.toDouble(), ice, far: true);
    }
    _peak(canvas, 26, 126, 54, ice);
    _peak(canvas, 57, 113, 64, ice);
    _peak(canvas, 83, 138, 38, ice);
    _peak(canvas, 161, 128, 46, ice, reverse: true);
    _peak(canvas, 192, 106, 65, ice, reverse: true);
    _peak(canvas, 219, 122, 56, ice, reverse: true);
    final coast = Path()
      ..moveTo(0, 143)
      ..cubicTo(45, 138, 70, 175, 124, 172)
      ..cubicTo(177, 170, 194, 136, 240, 139)
      ..lineTo(240, shore)
      ..lineTo(0, shore)
      ..close();
    canvas.drawPath(coast, ink..color = const Color(0xFF0A2441));
    final trees = math.Random(37);
    for (var x = 0; x < 240; x++) {
      final d = (x - 120).abs() / 120;
      final h = (1 + trees.nextDouble() * 7) * d + 1;
      final y = shore - 2 - 25 * d * d;
      canvas.drawLine(
        Offset(x.toDouble(), y - h),
        Offset(x.toDouble(), shore),
        ink
          ..color = Color.lerp(const Color(0xFF244663), const Color(0xFF0C213C), d)!
          ..strokeWidth = 1.1,
      );
    }
  }

  canvas.save();
  canvas.clipRect(const Rect.fromLTWH(0, 0, 240, shore));
  range();
  canvas.restore();
  canvas.save();
  canvas.clipRect(const Rect.fromLTRB(0, shore, 240, 240));
  canvas.translate(0, shore);
  canvas.scale(1, -.68);
  canvas.translate(0, -shore);
  range();
  canvas.restore();
  const lake = Rect.fromLTRB(0, shore, 240, 240);
  canvas.drawRect(
    lake,
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x80093657), Color(0xEC0C2140), Color(0xFF040F28)],
      ).createShader(lake),
  );
  glow(123, 196, 55, cyan.withValues(alpha: .22 + .2 * energy));
  for (var i = 0; i < 550; i++) {
    final x = rand.nextDouble() * 240;
    final y = shore + rand.nextDouble() * 66;
    final wave = (y - shore) / 66;
    final light = math.exp(-math.pow((x - 120) / (18 + 34 * wave), 2));
    final width = (1 + rand.nextDouble() * 16) * (.32 + wave);
    final color = rand.nextDouble() < .34 ? const Color(0xFF00122B) : Color.lerp(cyan, mint, rand.nextDouble())!;
    canvas.drawOval(
      Rect.fromCenter(center: Offset(x, y), width: width, height: .28 + wave * .75),
      ink..color = color.withValues(alpha: (.09 + .56 * light) * rand.nextDouble()),
    );
  }
  canvas.drawLine(
    const Offset(59, 174),
    const Offset(175, 174),
    ink
      ..strokeWidth = .5
      ..color = mint.withAlpha(175),
  );

  // The nearer trees are deliberately almost black, framing the lake.
  for (final side in [false, true]) {
    canvas.save();
    if (side) {
      canvas.translate(240, 0);
      canvas.scale(-1, 1);
    }
    final shoreLine = Path()
      ..moveTo(0, 164)
      ..lineTo(99, 203)
      ..lineTo(0, 208)
      ..close();
    canvas.drawPath(shoreLine, ink..color = const Color(0xFF091934));
    for (var x = 8; x < 93; x += 4) {
      _fir(
        canvas,
        Offset(x.toDouble(), 166 + x * .38),
        (1 - x / 97) * (19 + rand.nextDouble() * 24),
        rand,
        const Color(0xFF091934),
      );
    }
    canvas.drawPath(
      Path()
        ..moveTo(0, 178)
        ..quadraticBezierTo(85, 203, 113, 240)
        ..lineTo(0, 240)
        ..close(),
      ink..color = const Color(0xFF030D20),
    );
    for (final tree in const [
      (12, 201, 112),
      (28, 211, 98),
      (48, 217, 62),
      (62, 218, 50),
      (73, 228, 38),
      (92, 240, 32),
    ]) {
      _fir(
        canvas,
        Offset(tree.$1.toDouble(), tree.$2.toDouble()),
        tree.$3 * (.82 + .25 * rand.nextDouble()),
        rand,
        const Color(0xFF030D20),
      );
    }
    canvas.restore();
  }
  for (var i = 0; i < 40; i++) {
    final p = Offset(rand.nextDouble() * 240, 118 + rand.nextDouble() * 122);
    canvas.drawCircle(p, .22 + rand.nextDouble() * .48, ink..color = Colors.white.withAlpha(75 + rand.nextInt(138)));
  }
  canvas.restore();
}

void _curtain(Canvas canvas, Path edge, Color mint, Color cyan, double intensity) {
  final points = <Offset>[];
  final colors = <Color>[];
  final indices = <int>[];
  final curve = edge.computeMetrics().first;
  final count = curve.length.ceil() * 2;
  final noise = math.Random(153);
  for (var i = 0; i <= count; i++) {
    final p = curve.getTangentForOffset(curve.length * i / count)!.position;
    final x = p.dx;
    final t = i / count;
    final beam = .67 + .16 * math.sin(39 * t) + .06 * math.sin(83 * t) + .11 * noise.nextDouble();
    final length = 65 + 25 * math.sin(t * 21) + 12 * math.cos(t * 39) + noise.nextDouble() * 8;
    final delta = Offset((x - 122) * -.25, -length);
    final highlight = Color.lerp(mint, Colors.white, .12 + .13 * math.cos(t * 25))!;
    final weight = intensity * beam;
    final n = points.length;
    for (final (f, shade, strength) in [
      (-.14, mint, 0.0),
      (-.025, mint, .19),
      (0.0, highlight, .92),
      (.065, mint, .96),
      (.29, cyan, .61),
      (.61, cyan, .33),
      (1.0, const Color(0xFF9183ED), 0.0),
    ]) {
      points.add(p + delta * f);
      colors.add(shade.withValues(alpha: weight * strength));
    }
    if (i == 0) continue;
    for (var k = n; k < n + 6; k++) {
      indices.addAll([k - 7, k - 6, k, k - 6, k + 1, k]);
    }
  }
  final mesh = ui.Vertices(ui.VertexMode.triangles, points, colors: colors, indices: indices);
  canvas.drawVertices(mesh, BlendMode.dst, Paint());
  mesh.dispose();
}

void _peak(Canvas c, double x, double y, double width, Color ice, {bool far = false, bool reverse = false}) {
  c.save();
  c.translate(x, y);
  c.scale((reverse ? -1 : 1) * width / 100, (176 - y) / 100);
  void facet(Color color, List<double> coords) {
    final shape = Path()..moveTo(coords.first, coords[1]);
    for (var i = 2; i < coords.length; i += 2) {
      shape.lineTo(coords[i], coords[i + 1]);
    }
    c.drawPath(shape..close(), Paint()..color = color);
  }

  final shadow = far ? const Color(0xFF32547E) : const Color(0xFF162C51);
  final blue = far ? const Color(0xFF477198) : const Color(0xFF335581);
  final snow = far ? Color.lerp(blue, ice, .57)! : ice;
  facet(shadow, [
    -122,
    100,
    -64,
    52,
    -53,
    51,
    -38,
    37,
    -28,
    34,
    -15,
    15,
    -8,
    13,
    0,
    0,
    16,
    23,
    29,
    29,
    37,
    43,
    55,
    51,
    68,
    68,
    98,
    88,
    124,
    100,
  ]);
  facet(blue, [
    0,
    0,
    16,
    23,
    29,
    29,
    37,
    43,
    55,
    51,
    68,
    68,
    98,
    88,
    124,
    100,
    33,
    100,
    8,
    63,
    16,
    68,
    2,
    40,
    7,
    41,
    -5,
    22,
  ]);
  facet(snow, [
    0,
    0,
    16,
    23,
    29,
    29,
    37,
    43,
    55,
    51,
    67,
    67,
    42,
    51,
    35,
    52,
    19,
    32,
    16,
    39,
    8,
    23,
    7,
    31,
    -1,
    15,
    -8,
    24,
    -6,
    15,
    -23,
    30,
    -15,
    15,
    -8,
    13,
  ]);
  facet(blue, [-9, 16, -22, 37, -33, 43, -55, 63, -47, 49, -65, 54, -53, 51, -38, 37, -28, 34]);
  facet(snow, [-15, 15, -20, 26, -37, 39, -28, 34]);
  facet(shadow, [34, 51, 57, 70, 51, 61, 80, 90, 41, 70]);
  facet(snow.withAlpha(142), [4, 39, 22, 57, 17, 48, 38, 73, 24, 64, 20, 65]);
  c.restore();
}

void _fir(Canvas c, Offset base, double height, math.Random r, Color color) {
  final top = base.translate(0, -height);
  final shape = Path()..moveTo(top.dx, top.dy);
  for (final side in [1, -1]) {
    for (var k = 0; k < 12; k++) {
      final level = (side == 1 ? k + 1 : 12 - k) / 13;
      final b = top.translate(0, level * height);
      final w = side * (.026 + level * .18) * height * (.76 + r.nextDouble() * .3);
      final a = b.translate(w * .26, -height * .035);
      final tip = b.translate(w, height * (.04 + .065 * level));
      final fork = b.translate(w * .69, height * .042);
      final stub = b.translate(w * .57, height * .079);
      for (final p in side == 1 ? [a, fork, tip, stub] : [stub, tip, fork, a]) {
        shape.lineTo(p.dx, p.dy);
      }
    }
    if (side == 1) shape.lineTo(base.dx, base.dy);
  }
  c.drawPath(shape..close(), Paint()..color = color);
}
