import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:zeon/features/button_appearance/button_appearance.dart';
import 'package:zeon/features/home/widget/new_year/bauble.dart';

enum WinterStyle {
  north('Северное сияние', Color(0xff65edd3)),
  hearth('Тёплый дом', Color(0xffffbd70)),
  jewel('Ёлочный шар', Color(0xffffd78c));

  const WinterStyle(this.title, this.accent);
  final String title;
  final Color accent;
}

/// Paints the atmosphere behind the controls.
class WinterScene extends CustomPainter {
  WinterScene(this.style, this.phase, this.animation, this.diameter, this.compact) : super(repaint: animation);
  final WinterStyle style;
  final ButtonPhase phase;
  final Animation<double> animation;
  final double diameter;
  final bool compact;
  double get intensity => [.32, .64, 1.0][phase.index];
  @override
  void paint(Canvas c, Size size) {
    final w = size.width;
    final h = size.height;
    final center = compact ? Offset(16 + math.min(220, (w - 32) * .38) / 2, h / 2 + 30.5) : size.center(Offset.zero);
    final top = center.dy - diameter / 2;
    final random = math.Random(973);
    final accent = style.accent;
    final t = animation.value * 2 * math.pi;
    glow(c, center, diameter * 1.12, accent.withValues(alpha: .08 + .12 * intensity));
    if (style == WinterStyle.north) {
      final horizon = top - (compact ? 0 : 14);
      for (int band = 0; band < 3; band++) {
        final path = Path();
        double at(double u) => horizon + math.sin(u * 4.8 + band * .61 + .2 * math.sin(t)) * 34 + 20 * band;
        path.moveTo(0, at(0));
        for (int i = 1; i <= 72; i++) {
          final u = i / 72;
          path.lineTo(w * u, at(u));
        }
        for (int i = 72; i >= 0; i--) {
          final u = i / 72;
          path.lineTo(w * u, at(u) - 68 + math.cos(4 * u) * 22);
        }
        path.close();
        final col = [const Color(0xff8375fe), const Color(0xff1eccbc), const Color(0xff69ffbb)][band];
        c.drawPath(
          path,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                col.withValues(alpha: 0),
                col.withValues(alpha: .07 + .12 * intensity),
                col.withValues(alpha: 0),
              ],
            ).createShader(Rect.fromLTWH(0, horizon - 105, w, 160))
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
        );
      }
    }
    if (!compact && top > 102) {
      if (style == WinterStyle.hearth) {
        final maxY = (top - 40).clamp(110.0, 157.0);
        final span = math.max(1, (w / 460).round());
        double at(double u) => maxY - 48 * math.pow((u * span % 1 - .5) * 2, 2).toDouble();
        final cable = Path()..moveTo(-2, at(0));
        for (int i = 1; i <= 140; i++) {
          cable.lineTo(w * i / 140, at(i / 140));
        }
        c.drawPath(
          cable,
          Paint()
            ..color = const Color(0xff746358)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.15,
        );
        final count = (w / 32).round();
        for (int i = 0; i < count; i++) {
          final u = (i + .5) / count;
          final p = Offset(w * u, at(u));
          final angle = math.sin(i * 4) * .32;
          c.save();
          c.translate(p.dx, p.dy);
          c.rotate(angle);
          final heat = .65 + .35 * math.sin(t + i * 1.7);
          final on = i.isEven || phase != ButtonPhase.idle;
          final light = i % 4 == 0 ? const Color(0xffff8551) : const Color(0xffffcc75);
          c.drawRRect(
            RRect.fromRectAndRadius(const Rect.fromLTWH(-2.3, -1, 4.6, 5.6), const Radius.circular(1)),
            Paint()..color = const Color(0xffa8885f),
          );
          if (on) glow(c, const Offset(0, 8), 19 + 8 * heat, light.withValues(alpha: .23 + .3 * heat));
          c.drawOval(
            const Rect.fromLTWH(-3, 4, 6, 9),
            Paint()..color = on ? const Color(0xffffeec1) : const Color(0xff6a5349),
          );
          c.restore();
        }
      }
    }
    for (int i = 0; i < w * h / 1550; i++) {
      final x = random.nextDouble() * w;
      final v = random.nextDouble();
      final y = ((v + animation.value * (i % 5 == 0 ? 2 : 1)) % 1) * h;
      final p = Offset(x + math.sin(t + v * 20) * 7, y);
      final r = .35 + random.nextDouble() * 1.13;
      final opacity = (.15 + random.nextDouble() * .56) * (.84 + .16 * math.sin(t + v * 36));
      if (y < 74 ||
          y > h - 90 ||
          (center - p).distance < diameter / 2 + 3 ||
          (y > center.dy + diameter / 2 && y < center.dy + diameter / 2 + 78)) {
        continue;
      }
      if (i % 17 == 0) {
        snowCrystal(c, p, r * 4 + 2, Colors.white.withValues(alpha: opacity * .82));
      } else if (i % 8 == 0) {
        star(c, p, r * 4.4, accent.withValues(alpha: opacity));
      } else {
        c.drawCircle(p, r, Paint()..color = Colors.white.withValues(alpha: opacity));
      }
    }
    for (final a in [3.44, 4.02, 5.56, 6.17, .66, 2.46]) {
      final p = center + Offset.fromDirection(a, diameter * .61 + 4 * math.sin(a * 17));
      glow(c, p, 10, accent.withValues(alpha: .23));
      star(c, p, 4.8 + 2.0 * math.sin(t + a * 12), Color.lerp(Colors.white, accent, .3)!);
    }
  }

  @override
  bool shouldRepaint(WinterScene old) =>
      old.phase != phase ||
      old.style != style ||
      old.diameter != diameter ||
      old.compact != compact ||
      old.animation != animation;
}
