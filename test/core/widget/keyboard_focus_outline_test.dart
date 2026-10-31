import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/core/theme/app_theme.dart';
import 'package:zeon/core/theme/app_theme_mode.dart';
import 'package:zeon/core/widget/keyboard_focus_outline.dart';

Finder get visibleOutlines => find.byWidgetPredicate(
      (widget) => widget is CustomPaint && widget.foregroundPainter is KeyboardFocusOutlinePainter,
    );

void main() {

  setUp(() {
    KeyboardFocusMode.resetForTest();
  });

  tearDown(() {
    KeyboardFocusMode.resetForTest();
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  testWidgets('PC / desktop: mouse click removes focus outline, keyboard movement enables it', (tester) async {
    final theme = AppTheme(AppThemeMode.dark, 'Montserrat').darkTheme(null);
    final button1Focus = FocusNode();
    final button2Focus = FocusNode();
    addTearDown(button1Focus.dispose);
    addTearDown(button2Focus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton(
                  focusNode: button1Focus,
                  onPressed: () {},
                  child: const Text('Button 1'),
                ),
                FilledButton(
                  focusNode: button2Focus,
                  onPressed: () {},
                  child: const Text('Button 2'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // On PC start, no outlines are visible
    expect(visibleOutlines, findsNothing);

    // Navigating with keyboard movement key (Tab) enables focus outline
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(button1Focus.hasFocus, isTrue);
    expect(visibleOutlines, findsOneWidget);

    // Navigating with ArrowDown moves focus and keeps outline visible
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(button2Focus.hasFocus, isTrue);
    expect(visibleOutlines, findsOneWidget);

    // Clicking with mouse anywhere removes the focus outline from the whole app
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.down(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(visibleOutlines, findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(visibleOutlines, findsNothing);

    // Typing regular text (non-movement keys) does NOT enable the focus outline
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pumpAndSettle();
    expect(visibleOutlines, findsNothing);

    // Keyboard movement (Tab) brings the focus outline back
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(visibleOutlines, findsOneWidget);

    // Direct mouse click on the focused button removes the outline
    await gesture.down(tester.getCenter(find.text('Button 1')));
    await tester.pumpAndSettle();
    expect(visibleOutlines, findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(visibleOutlines, findsNothing);
  });

  testWidgets('isMovementKey identifies navigation keys and ignores typing keys', (tester) async {
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.arrowDown), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.arrowUp), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.arrowLeft), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.arrowRight), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.tab), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.pageDown), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.pageUp), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.home), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.end), isTrue);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.select), isTrue);

    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.keyA), isFalse);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.digit1), isFalse);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.backspace), isFalse);
    expect(KeyboardFocusMode.isMovementKey(LogicalKeyboardKey.controlLeft), isFalse);
  });

  testWidgets('TV mode starts with keyboard focus enabled', (tester) async {
    KeyboardFocusMode.setTelevision(true);
    final theme = AppTheme(AppThemeMode.dark, 'Montserrat').darkTheme(null);

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(
            child: FilledButton(
              autofocus: true,
              onPressed: () {},
              child: const Text('TV Button'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(visibleOutlines, findsOneWidget);
  });
}
