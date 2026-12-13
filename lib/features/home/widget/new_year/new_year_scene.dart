import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zeon/features/button_appearance/button_appearance.dart';
import 'package:zeon/features/home/widget/new_year/bauble.dart';

const _gold = Color(0xffffd78c);

/// The crown follows the actual dial when the page scrolls. It neither enlarges
/// the tap target nor consumes space in HomeConnectionLayout.
class NewYearDial extends StatelessWidget {
  const NewYearDial({
    super.key,
    required this.child,
    required this.diameter,
    required this.viewportHeight,
    required this.compact,
  });

  final Widget child;
  final double diameter;
  final double viewportHeight;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final extra = math.max(0.0, MediaQuery.textScalerOf(context).scale(20) - 20);
    final clearance = (compact ? 50 : 108) + extra * (compact ? 1 : 2);
    final thread = math.min(280.0, (viewportHeight - diameter) / 2 - clearance);
    return Stack(
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: [
        if (thread >= 30)
          Positioned(
            left: 0,
            right: 0,
            top: -thread,
            height: thread + 4,
            child: const IgnorePointer(child: CustomPaint(painter: _Hanger())),
          ),
        child,
      ],
    );
  }
}

class _Hanger extends CustomPainter {
  const _Hanger();

  @override
  void paint(Canvas canvas, Size size) => ornamentCap(canvas, Offset(size.width / 2, size.height - 2), size.height - 2);

  @override
  bool shouldRepaint(_Hanger oldDelegate) => false;
}

/// Decorative layers between the world map and Home's controls.
class NewYearScene extends StatefulWidget {
  const NewYearScene({
    super.key,
    required this.phase,
    required this.diameter,
    required this.compact,
    this.dialKey,
    this.still = false,
  });

  final ButtonPhase phase;
  final GlobalKey? dialKey;
  final double diameter;
  final bool compact;
  final bool still;

  @override
  State<NewYearScene> createState() => _NewYearSceneState();
}

class _NewYearSceneState extends State<NewYearScene> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _snow = AnimationController(vsync: this, value: .09, duration: const Duration(seconds: 24));
  bool _motionAllowed = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _foreground = binding.lifecycleState == null || binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motionAllowed = TickerMode.of(context) && !MediaQuery.disableAnimationsOf(context);
    _syncMotion();
  }

  @override
  void didUpdateWidget(NewYearScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.still != widget.still) _syncMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncMotion();
  }

  void _syncMotion() {
    if (_foreground && _motionAllowed && !widget.still) {
      if (!_snow.isAnimating) _snow.repeat();
    } else if (_snow.isAnimating) {
      _snow.stop();
    }
  }

  // The desktop panel can move the dial up when it grows. Read the actual
  // centre at paint time, after layout, just like the map's connection waves.
  Offset? _dialCenter() {
    final face = widget.dialKey?.currentContext?.findRenderObject();
    final scene = context.findRenderObject();
    if (face is! RenderBox || scene is! RenderBox || !face.hasSize || !face.attached || !scene.hasSize) return null;
    return scene.globalToLocal(face.localToGlobal(face.size.center(Offset.zero)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _snow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A Stack alone does not clip a painter whose layout bounds fit. Clip the
    // needles, glow and drifting snow at the edge next to the desktop rail.
    return IgnorePointer(
      child: ExcludeSemantics(
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: CustomPaint(painter: _Branches(widget.phase, widget.diameter, widget.compact), isComplex: true),
              ),
              RepaintBoundary(
                child: CustomPaint(
                  painter: _Snowfall(_snow, widget.diameter, widget.compact, _dialCenter),
                  willChange: _snow.isAnimating,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Offset _center(Size size, bool compact) => compact
    ? Offset(16 + math.min(220.0, (size.width - 32) * .38) / 2, size.height / 2 + 46)
    : size.center(Offset.zero);

class _Branches extends CustomPainter {
  const _Branches(this.phase, this.diameter, this.compact);

  final ButtonPhase phase;
  final double diameter;
  final bool compact;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final center = _center(size, compact);
    final alpha = switch (phase) {
      ButtonPhase.idle => .12,
      ButtonPhase.connecting => .16,
      ButtonPhase.connected => .20,
    };
    glow(canvas, center, diameter * 1.12, _gold.withValues(alpha: alpha));
    if (compact) return;
    // Scale down in the gap between the header and dial on short phones.
    final top = center.dy - diameter / 2;
    final scale = ((top - 104) / 150).clamp(.55, 1.0);
    final random = math.Random(973);
    for (final reverse in [false, true]) {
      canvas.save();
      canvas.translate(reverse ? size.width : 0, 104 + 74 * scale);
      canvas.scale(reverse ? -scale : scale, scale);
      _paintBough(canvas, size.width.clamp(300.0, 530.0), random);
      canvas.restore();
    }
  }

  void _paintBough(Canvas c, double width, math.Random random) {
    final stem = Paint()
      ..color = const Color(0xff4d4933)
      ..strokeWidth = 1.8;
    final needle = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.2;
    for (var j = -2; j <= 2; j++) {
      final start = Offset(-7, j * 17.0);
      final end = Offset(width * (.18 + .16 * random.nextDouble()), j * 32 + random.nextDouble() * 19);
      final branch = end - start;
      final length = branch.distance;
      c.save();
      c.translate(start.dx, start.dy);
      c.rotate(branch.direction);
      c.drawLine(Offset.zero, Offset(length, 0), stem);
      for (double i = 0; i < length; i += 1.12) {
        final n = (12 + random.nextDouble() * 16) * math.min(1.0, (length - i) / 32 + .18);
        for (final side in const [-1, 1]) {
          final point = Offset(i + n * (.40 + random.nextDouble() * .43), side * n * (.45 + random.nextDouble() * .42));
          needle.color = Color.lerp(const Color(0xff0b2b24), const Color(0xff5d9476), random.nextDouble() * .76)!;
          c.drawLine(Offset(i, 0), point, needle);
        }
      }
      c.restore();
    }
    final bulb = Paint()..color = const Color(0xffffe9b2);
    for (var j = 0; j < 6; j++) {
      final p = Offset(7 + j * 14, math.cos(j * 2) * 28);
      glow(c, p, 14, const Color(0x91ffb64e));
      c.drawCircle(p, 2.2, bulb);
    }
  }

  @override
  bool shouldRepaint(_Branches old) => old.phase != phase || old.diameter != diameter || old.compact != compact;
}

class _Snowfall extends CustomPainter {
  _Snowfall(this.time, this.diameter, this.compact, this.dialCenter) : super(repaint: time);

  final Animation<double> time;
  final Offset? Function() dialCenter;
  final double diameter;
  final bool compact;

  // Reuse the same initial coordinates and speeds across repaints, connection
  // changes and resizes. Each flake completes one or two descents per loop.
  static final _flakes = _seeds();
  static List<({double x, double y, double radius, double alpha})> _seeds() {
    final random = math.Random(749);
    return List.generate(
      440,
      (_) => (
        x: random.nextDouble(),
        y: random.nextDouble(),
        radius: .35 + random.nextDouble() * 1.13,
        alpha: .17 + random.nextDouble() * .54,
      ),
    );
  }

  @override
  void paint(Canvas c, Size size) {
    if (size.isEmpty) return;
    final center = dialCenter() ?? _center(size, compact);
    final angle = time.value * 2 * math.pi;
    final count = math.min(_flakes.length, (size.width * size.height / 1550).ceil());
    final pen = Paint();
    for (var i = 0; i < count; i++) {
      final flake = _flakes[i];
      final y = ((flake.y + time.value * (i % 3 == 0 ? 2 : 1)) % 1) * size.height;
      if (y < 72 || y > size.height - 20) continue;
      final x = flake.x * size.width + math.sin(angle * 2 + flake.y * 20) * 9;
      final p = Offset(x, y);
      if ((center - p).distance < diameter / 2 + 3) continue;
      final fade = math.min(1.0, math.min(y - 72, size.height - 20 - y) / 42);
      final opacity = flake.alpha * fade * (.84 + .16 * math.sin(angle + flake.y * 36));
      if (i % 14 == 0) {
        snowCrystal(c, p, flake.radius * 4 + 2, Colors.white.withValues(alpha: opacity));
      } else if (i % 9 == 0) {
        star(c, p, flake.radius * 4.4, _gold.withValues(alpha: opacity));
      } else {
        c.drawCircle(p, flake.radius, pen..color = Colors.white.withValues(alpha: opacity));
      }
    }
    for (final a in const [3.44, 4.02, 5.56, 6.17, .66, 2.46]) {
      final p = center + Offset.fromDirection(a, diameter * .61 + 4 * math.sin(a * 17));
      glow(c, p, 10, _gold.withValues(alpha: .23));
      star(c, p, 4.8 + 2.0 * math.sin(angle + a * 12), const Color(0xfffff3dd));
    }
  }

  @override
  bool shouldRepaint(_Snowfall old) => true; // The measured dial can move while motion is reduced.
}
