import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:zeon/features/button_appearance/button_appearance.dart';

// Share in-flight work and the three finished images across rebuilds. A
// preview can supply a different bundle without retaining it after disposal.
final _appearances = Expando<Future<ButtonAppearance>>();

Future<ButtonAppearance> baubleAppearance(AssetBundle bundle) => _appearances[bundle] ??= _renderAppearance(bundle);

Future<ButtonAppearance> _renderAppearance(AssetBundle bundle) async {
  ui.Image? mark;
  try {
    mark = await _loadLogo(bundle);
    final pictures = <ButtonPhase, ButtonPicture>{};
    for (final phase in ButtonPhase.values) {
      pictures[phase] = await _renderPhase(phase, mark);
    }
    return ButtonAppearance(preset: ButtonPreset.custom, name: 'Ёлочный шар', pictures: Map.unmodifiable(pictures));
  } catch (_) {
    _appearances[bundle] = null;
    rethrow;
  } finally {
    mark?.dispose();
  }
}

Future<ui.Image> _loadLogo(AssetBundle bundle) async {
  final data = await bundle.load('assets/images/2x/logo-black_1@2x.png');
  final codec = await ui.instantiateImageCodec(Uint8List.sublistView(data));
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

Future<ButtonPicture> _renderPhase(ButtonPhase phase, ui.Image mark) async {
  final recorder = ui.PictureRecorder();
  ui.Picture? picture;
  ui.Image? image;
  try {
    final canvas = Canvas(recorder)..scale(3);
    canvas.clipPath(Path()..addOval(const Rect.fromLTWH(0, 0, 240, 240)));
    drawBauble(canvas, phase);
    canvas.drawImageRect(
      mark,
      Rect.fromLTWH(0, 0, mark.width.toDouble(), mark.height.toDouble()),
      const Rect.fromLTWH(86, 87, 68, 66),
      Paint()
        ..filterQuality = FilterQuality.high
        ..colorFilter = const ColorFilter.mode(Color(0xffffebc1), BlendMode.srcIn),
    );
    picture = recorder.endRecording();
    image = await picture.toImage(720, 720);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) throw StateError('Не удалось отрисовать кнопку');
    return ButtonPicture(MemoryImage(Uint8List.sublistView(bytes)));
  } finally {
    if (recorder.isRecording) recorder.endRecording().dispose();
    picture?.dispose();
    image?.dispose();
  }
}

const _brass = [
  Color(0xff78401c),
  Color(0xffedba63),
  Color(0xffffefc0),
  Color(0xffb7752c),
  Color(0xfff7ca70),
  Color(0xff8d5625),
];
const _warm = Color(0xffffd791);

void star(Canvas c, Offset point, double r, Color color, {double width = .72}) {
  final path = Path();
  c.save();
  c.translate(point.dx, point.dy);
  c.scale(width, 1);
  path.moveTo(0, -r);
  for (var i = 0; i < 4; i++) {
    final a = math.pi * i / 2;
    final u = Offset(math.sin(a), -math.cos(a));
    final v = Offset(math.cos(a), math.sin(a));
    final t = (u + v) * (.065 * r);
    path.quadraticBezierTo(t.dx, t.dy, v.dx * r, v.dy * r);
  }
  c.drawPath(path, Paint()..color = color);
  c.restore();
}

void glow(Canvas c, Offset center, double r, Color color) {
  final rect = Rect.fromCircle(center: center, radius: r);
  c.drawCircle(
    center,
    r,
    Paint()..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)]).createShader(rect),
  );
}

void snowCrystal(Canvas c, Offset p, double r, Color color) {
  c.save();
  c.translate(p.dx, p.dy);
  final pen = Paint()
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke
    ..strokeWidth = r * .075
    ..color = color;
  final path = Path()
    ..moveTo(0, 0)
    ..lineTo(0, r);
  for (final side in [-1, 1]) {
    path.moveTo(0, r * .54);
    path.lineTo(side * r * .24, r * .75);
    path.moveTo(0, r * .78);
    path.lineTo(side * r * .14, r * .92);
  }
  for (int i = 0; i < 6; i++) {
    c.drawPath(path, pen);
    c.rotate(math.pi / 3);
  }
  c.restore();
}

/// Painted enamel behind the single flat ZEON mark.
void drawBauble(Canvas c, ButtonPhase phase) {
  const center = Offset(120, 120);
  const rect = Rect.fromLTWH(0, 0, 240, 240);
  final power = [.03, .47, 1.0][phase.index];
  Color enamel(int off, int on) => Color.lerp(Color(off), Color(on), power)!;
  final brush = Paint();
  final base = RadialGradient(
    center: const Alignment(-.32, -.47),
    radius: .79,
    colors: [
      enamel(0xff617283, 0xff32bb86),
      enamel(0xff34404d, 0xff00604b),
      enamel(0xff141c2a, 0xff003129),
      const Color(0xff080e18),
      enamel(0xff3f4956, 0xff108062),
    ],
    stops: const [0, .28, .64, .83, 1],
  );
  c.drawRect(rect, brush..shader = base.createShader(rect));
  c.drawCircle(
    center,
    120,
    Paint()
      ..shader = RadialGradient(
        colors: [
          Colors.transparent,
          Colors.transparent,
          const Color(0x33000110),
          enamel(0xff9ba4b2, 0xff58edb0).withValues(alpha: .55),
        ],
        stops: const [0, .72, .93, 1],
      ).createShader(rect),
  );
  // Micro-flakes, distributed across the surface instead of a regular grid.
  final random = math.Random(475);
  for (int i = 0; i < 1450; i++) {
    final p = Offset(random.nextDouble() * 240, random.nextDouble() * 240);
    c.drawCircle(
      p,
      .15 + random.nextDouble() * .5,
      Paint()..color = (i % 3 == 0 ? _warm : Colors.white).withValues(alpha: random.nextDouble() * .37),
    );
  }
  final gold = const LinearGradient(
    colors: _brass,
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  ).createShader(rect);
  final wire = Paint()
    ..style = PaintingStyle.stroke
    ..shader = gold
    ..strokeWidth = 1.1;
  for (final mirror in [false, true]) {
    c.save();
    if (mirror) {
      c.translate(0, 240);
      c.scale(1, -1);
    }
    // Engraved bands over the poles of the sphere.
    for (final base in [24.0, 28.0, 53.0]) {
      final path = Path()
        ..moveTo(0, base - 23)
        ..quadraticBezierTo(120, base + 26, 240, base - 23);
      c.drawPath(path, wire..strokeWidth = base == 28 ? 2.2 : .85);
    }
    for (int i = -5; i <= 5; i++) {
      final x = i * 20.0;
      final y = 42 - x * x * .00168;
      if (i.isEven) {
        snowCrystal(c, Offset(120 + x, y), 8.6, _warm);
      } else {
        star(c, Offset(120 + x, y), 5.3, const Color(0xffffeec1));
      }
    }
    for (int i = 0; i < 66; i++) {
      final x = i * 3.6 - 117;
      c.drawCircle(Offset(x + 120, 60 - x * x * .00170), .82, Paint()..color = _warm);
    }
    c.restore();
  }
  final light = Paint()
    ..shader = const LinearGradient(
      colors: [Color(0x9affffff), Color(0x0bffffff)],
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
    ).createShader(const Rect.fromLTWH(27, 19, 68, 78));
  c.drawPath(
    Path()
      ..moveTo(24, 84)
      ..cubicTo(32, 48, 69, 17, 113, 13)
      ..cubicTo(78, 28, 52, 56, 48, 81)
      ..quadraticBezierTo(36, 104, 24, 84),
    light,
  );
  final arc = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3
    ..strokeCap = StrokeCap.round
    ..color = const Color(0xbbfffbdf);
  c.drawArc(rect.deflate(8), 3.52, .83, false, arc);
  c.drawArc(
    rect.deflate(6.5),
    .14,
    .64,
    false,
    arc
      ..color = const Color(0x99faf1c8)
      ..strokeWidth = 1.5,
  );
  for (final a in [const Offset(51, 116), const Offset(189, 124)]) {
    snowCrystal(c, a, 14, const Color(0xfff7dca4));
  }
  for (final p in [
    const Offset(73, 73),
    const Offset(175, 161),
    const Offset(30, 148),
    const Offset(198, 82),
    const Offset(149, 68),
    const Offset(94, 169),
  ]) {
    glow(c, p, 12, const Color(0x78ffdd93));
    star(c, p, 6.5, Colors.white);
  }
  c.drawCircle(center, 119, wire..strokeWidth = 1.6);
}

/// The metal crown stays outside the tappable ring.
void ornamentCap(Canvas c, Offset anchor, double length) {
  c.save();
  c.translate(anchor.dx, anchor.dy);
  final thread = Paint()
    ..shader = const LinearGradient(
      colors: [Color(0x00f0b85e), Color(0xffe2b35d)],
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
    ).createShader(Rect.fromLTWH(-1, -length, 2, length))
    ..strokeWidth = 1.4;
  c.drawLine(Offset(0, -length), const Offset(0, -27), thread);
  final metal = Paint()
    ..shader = const LinearGradient(colors: _brass).createShader(const Rect.fromLTWH(-19, -24, 38, 24));
  c.drawCircle(
    const Offset(0, -22),
    7,
    metal
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4,
  );
  c.drawRRect(
    RRect.fromRectAndRadius(const Rect.fromLTWH(-17, -16, 34, 18), const Radius.circular(4)),
    metal..style = PaintingStyle.fill,
  );
  for (int i = -4; i <= 4; i++) {
    c.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(i * 3.5 - 1, -13, 2, 14), const Radius.circular(1)),
      Paint()..color = const Color(0x700f0904),
    );
  }
  c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-18, -16, 36, 4), const Radius.circular(2)), metal);
  c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-19, -3, 38, 5), const Radius.circular(2)), metal);
  c.restore();
}
