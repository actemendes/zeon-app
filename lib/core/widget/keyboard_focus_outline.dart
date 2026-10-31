import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Controls whether keyboard/remote focus outlines are visible across the app.
///
/// On desktop and mobile, pointer/mouse clicks remove focus outlines from all
/// controls. Focus outlines are enabled only when keyboard navigation movements
/// (arrows, tab, d-pad, page navigation) are performed.
///
/// On TV platforms, visible focus is enabled by default to support leanback navigation.
abstract final class KeyboardFocusMode {
  static bool _isTelevision = false;
  static bool _pointerRouteRegistered = false;

  /// Returns true if [key] represents a navigation movement key.
  static bool isMovementKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.home ||
        key == LogicalKeyboardKey.end ||
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight;
  }

  static void _ensurePointerRouter() {
    if (!_pointerRouteRegistered) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_handlePointerEvent);
      _pointerRouteRegistered = true;
    }
  }

  static void _ensureKeyboardHandler() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  /// Ensures global pointer and keyboard listeners are registered.
  static void ensureInitialized({bool? isTelevision}) {
    if (isTelevision != null) {
      _isTelevision = isTelevision;
    }
    _ensurePointerRouter();
    _ensureKeyboardHandler();
    if (_isTelevision) {
      enableKeyboardFocus();
    } else if (FocusManager.instance.highlightStrategy == FocusHighlightStrategy.automatic) {
      disableKeyboardFocus();
    }
  }

  /// Configures TV presentation mode.
  static void setTelevision(bool isTelevision) {
    _isTelevision = isTelevision;
    ensureInitialized(isTelevision: isTelevision);
    if (isTelevision) {
      enableKeyboardFocus();
    } else {
      disableKeyboardFocus();
    }
  }

  /// Enables keyboard focus outlines across the application.
  static void enableKeyboardFocus() {
    if (FocusManager.instance.highlightStrategy != FocusHighlightStrategy.alwaysTraditional) {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    }
  }

  /// Disables keyboard focus outlines across the application.
  static void disableKeyboardFocus() {
    if (FocusManager.instance.highlightStrategy != FocusHighlightStrategy.alwaysTouch) {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTouch;
    }
  }

  static void _handlePointerEvent(PointerEvent event) {
    if (_isTelevision) return;
    if (event is PointerDownEvent || event is PointerUpEvent) {
      if (event.kind == PointerDeviceKind.mouse ||
          event.kind == PointerDeviceKind.trackpad ||
          event.kind == PointerDeviceKind.touch ||
          event.kind == PointerDeviceKind.stylus) {
        disableKeyboardFocus();
      }
    }
  }

  static bool _handleKeyEvent(KeyEvent event) {
    if (event is KeyDownEvent) {
      if (isMovementKey(event.logicalKey)) {
        enableKeyboardFocus();
      }
    }
    return false;
  }

  @visibleForTesting
  static void resetForTest() {
    if (_pointerRouteRegistered) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_handlePointerEvent);
      _pointerRouteRegistered = false;
    }
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
  }
}

/// A foreground cue for the enclosing control's keyboard/remote focus.
/// It adds no focus target, padding, animation, or touch-mode decoration.
class KeyboardFocusOutline extends StatefulWidget {
  const KeyboardFocusOutline({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(14)),
    this.outset = 0,
    this.includeDescendantFocus = false,
    this.focused,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final double outset;
  final bool includeDescendantFocus;

  /// For composite Material controls whose focus node is inside [child].
  final bool? focused;

  /// Wraps the whole padded Material button without replacing its local style.
  static Widget buttonBuilder(BuildContext context, Set<WidgetState> states, Widget? child) =>
      KeyboardFocusOutline(child: child ?? const SizedBox.shrink());

  @override
  State<KeyboardFocusOutline> createState() => _KeyboardFocusOutlineState();
}

class _KeyboardFocusOutlineState extends State<KeyboardFocusOutline> {
  @override
  void initState() {
    super.initState();
    KeyboardFocusMode.ensureInitialized();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  void _highlightModeChanged(FocusHighlightMode _) => setState(() {});

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final node = Focus.maybeOf(context);
    final focused =
        widget.focused ?? ((widget.includeDescendantFocus ? node?.hasFocus : node?.hasPrimaryFocus) ?? false);
    final visible = focused && FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return CustomPaint(
      foregroundPainter: visible
          ? KeyboardFocusOutlinePainter.fromTheme(
              Theme.of(context),
              borderRadius: widget.borderRadius,
              outset: widget.outset,
            )
          : null,
      child: widget.child,
    );
  }
}

class KeyboardFocusOutlinePainter extends CustomPainter {
  const KeyboardFocusOutlinePainter({
    required this.color,
    required this.borderRadius,
    required this.outset,
    this.separatorColor = const Color(0xFF101010),
    this.separatorWidth = 8,
  });

  factory KeyboardFocusOutlinePainter.fromTheme(
    ThemeData theme, {
    required BorderRadius borderRadius,
    required double outset,
  }) {
    final colors = theme.colorScheme;
    final light = colors.brightness == Brightness.light;
    return KeyboardFocusOutlinePainter(
      color: light ? Color.lerp(colors.primary, colors.onSurface, .45)! : colors.primary,
      separatorColor: light ? colors.surface : const Color(0xFF101010),
      separatorWidth: light ? 6 : 8,
      borderRadius: borderRadius,
      outset: outset,
    );
  }

  final Color color;
  final BorderRadius borderRadius;
  final double outset;
  final Color separatorColor;
  final double separatorWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = (Offset.zero & size).inflate(outset).deflate(4);
    if (bounds.isEmpty) return;
    final outline = borderRadius.toRRect(bounds);
    // Separate focus from selected green controls without a black edge in Light.
    canvas.drawRRect(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = separatorWidth
        ..color = separatorColor,
    );
    canvas.drawRRect(
      outline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(KeyboardFocusOutlinePainter oldDelegate) =>
      color != oldDelegate.color ||
      separatorColor != oldDelegate.separatorColor ||
      separatorWidth != oldDelegate.separatorWidth ||
      borderRadius != oldDelegate.borderRadius ||
      outset != oldDelegate.outset;
}
