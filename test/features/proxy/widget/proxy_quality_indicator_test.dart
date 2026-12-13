import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zeon/features/proxy/widget/proxy_quality_indicator.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

void main() {
  test('formats every explicit URLTest status unambiguously', () {
    expect(formatOutboundPing(OutboundInfo(urlTestStatus: 'not_tested')), '-');
    expect(formatOutboundPing(OutboundInfo(urlTestStatus: 'checking')), '...');
    expect(formatOutboundPing(OutboundInfo(urlTestStatus: 'success', urlTestDelay: 42)), '42 ms');
    expect(formatOutboundPing(OutboundInfo(urlTestStatus: 'failed')), '✕');
  });

  test('success without a valid delay is displayed as failed', () {
    expect(formatOutboundPing(OutboundInfo(urlTestStatus: 'success')), '✕');
    expect(formatOutboundPing(OutboundInfo(urlTestStatus: 'success', urlTestDelay: 65535)), '✕');
  });

  test('internet-only results keep their measured delay for eligible and legacy servers', () {
    final partial = OutboundInfo(
      urlTestStatus: 'internet_only',
      urlTestDelay: 180,
      success: false,
      errorType: 'deadline',
    );
    expect(outboundPingStatus(partial), ProxyPingStatus.internetOnly);
    expect(formatOutboundPing(partial), '180 ms');
    expect(proxyPingFailed(partial), isFalse);
    expect(partial.success, isFalse);
    partial
      ..success = true
      ..errorType = 'none';
    expect(outboundPingStatus(partial), ProxyPingStatus.internetOnly);
    expect(formatOutboundPing(partial), '180 ms');
    expect(proxyPingFailed(partial), isFalse);
    for (final delay in [0, 65535]) {
      partial.urlTestDelay = delay;
      expect(formatOutboundPing(partial), '✕');
    }
  });

  test('supports results from older cores without explicit status', () {
    expect(formatOutboundPing(OutboundInfo(urlTestDelay: 85)), '85 ms');
    expect(formatOutboundPing(OutboundInfo(errorType: 'timeout')), '✕');
    expect(formatOutboundPing(OutboundInfo()), '-');
  });

  test('sorts reachable servers before partial results, then pending and failed servers', () {
    final items = [
      OutboundInfo(tag: 'failed', urlTestStatus: 'failed'),
      OutboundInfo(tag: 'checking', urlTestStatus: 'checking'),
      OutboundInfo(tag: 'not-tested', urlTestStatus: 'not_tested'),
      OutboundInfo(tag: 'slow', urlTestStatus: 'success', urlTestDelay: 220, healthScore: 70),
      OutboundInfo(tag: 'partial-a', urlTestStatus: 'internet_only', urlTestDelay: 80, healthScore: 100),
      OutboundInfo(tag: 'partial-b', urlTestStatus: 'internet_only', urlTestDelay: 20),
      OutboundInfo(tag: 'fast', urlTestStatus: 'success', urlTestDelay: 40, healthScore: 95),
    ]..sort(compareOutboundsByPingQuality);

    expect(items.map((e) => e.tag), ['fast', 'slow', 'partial-b', 'partial-a', 'checking', 'not-tested', 'failed']);
  });

  for (final (status, filled) in [('checking', 0), ('success', 3), ('internet_only', 3)]) {
    testWidgets('$status draws $filled filled bars for a score of 75', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: QualityBars.fromOutbound(
              OutboundInfo(urlTestStatus: status, urlTestDelay: 42, healthScore: 75, success: true),
              activeColor: Colors.green,
              inactiveColor: Colors.grey,
            ),
          ),
        ),
      );

      final boxes = tester.widgetList<DecoratedBox>(
        find.descendant(of: find.byType(QualityBars), matching: find.byType(DecoratedBox)),
      );
      final colors = boxes.map((box) => (box.decoration as BoxDecoration).color);
      expect(colors, List.generate(4, (index) => index < filled ? Colors.green : Colors.grey));
    });
  }
}
