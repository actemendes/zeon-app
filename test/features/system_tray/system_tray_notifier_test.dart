import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Endian;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zeon/core/localization/translations.dart';
import 'package:zeon/core/preferences/preferences_provider.dart';
import 'package:zeon/features/connection/model/connection_status.dart';
import 'package:zeon/features/connection/notifier/connection_notifier.dart';
import 'package:zeon/features/proxy/active/active_proxy_notifier.dart';
import 'package:zeon/features/system_tray/notifier/system_tray_notifier.dart';
import 'package:zeon/zeoncore/generated/v2/hcore/hcore.pb.dart';

class _Connection extends ConnectionNotifier {
  final events = StreamController<ConnectionStatus>.broadcast(sync: true);
  @override
  Stream<ConnectionStatus> build() => events.stream;
}

class _Proxy extends ActiveProxyNotifier {
  final events = StreamController<OutboundInfo>.broadcast(sync: true);
  @override
  Stream<OutboundInfo> build() => events.stream;
}

void main() {
  testWidgets('Windows tray exists before any VPN event, survives a missing proxy and disconnect', (tester) async {
    const channel = MethodChannel('tray_manager');
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final vpn = _Connection();
    final proxy = _Proxy();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final t = TranslationsEn();
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWith((ref) => prefs),
        translationsProvider.overrideWith((ref) => t),
        connectionNotifierProvider.overrideWith(() => vpn),
        activeProxyNotifierProvider.overrideWith(() => proxy),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await vpn.events.close();
      await proxy.events.close();
    });
    await container.read(sharedPreferencesProvider.future);
    await container.read(translationsProvider.future);
    final listen = container.listen(systemTrayNotifierProvider, (_, _) {});
    addTearDown(listen.close);
    await tester.pump(Duration.zero);

    Map<Object?, Object?> lastArgs(String name) =>
        calls.lastWhere((call) => call.method == name).arguments as Map<Object?, Object?>;
    String icon() => lastArgs('setIcon')['iconPath']! as String;
    String tooltip() => lastArgs('setToolTip')['toolTip']! as String;
    Map<Object?, Object?> menuItem(String key) {
      final menu = lastArgs('setContextMenu')['menu']! as Map<Object?, Object?>;
      final entries = menu['items']! as List;
      return entries.cast<Map<Object?, Object?>>().singleWhere((item) => item['key'] == key);
    }

    expect(listen.read().hasValue, isTrue);
    expect(icon().replaceAll('\\', '/'), endsWith('assets/images/source/zeon.ico'));
    final asset = await tester.runAsync(() => rootBundle.load('assets/images/source/zeon.ico'));
    expect(asset!.getUint16(2, Endian.little), 1); // ICO, not a cursor or a PNG.
    expect(menuItem('quit')['disabled'], isFalse);
    expect(menuItem('connection')['disabled'], isTrue);
    expect(proxy.events.hasListener, isFalse);
    final idle = icon();
    await container.read(systemTrayNotifierProvider.notifier).onTrayIconRightMouseDown();
    expect(calls.last.method, 'popUpContextMenu');

    Future<void> transition(ConnectionStatus state) async {
      vpn.events.add(state);
      await tester.pump(Duration.zero);
      expect(listen.read().hasValue, isTrue);
    }

    await transition(const Disconnected());
    expect(icon(), idle);
    expect(menuItem('connection')['label'], t.connection.connect);
    expect(menuItem('connection')['disabled'], isFalse);
    expect(proxy.events.hasListener, isFalse);

    await transition(const Connecting());
    expect(menuItem('connection')['disabled'], isTrue);
    await transition(const Connected());
    expect(icon(), endsWith('tray_icon_connected.ico'));
    expect(menuItem('connection')['label'], t.connection.disconnect);
    expect(menuItem('connection')['disabled'], isFalse);
    expect(tooltip(), contains(t.connection.connected));
    expect(tooltip(), isNot(contains('ms')));

    proxy.events.add(OutboundInfo(urlTestDelay: 42));
    await tester.pump(Duration.zero);
    expect(tooltip(), contains('42ms'));
    proxy.events.add(OutboundInfo(urlTestDelay: 65000));
    await tester.pump(Duration.zero);
    expect(tooltip(), isNot(contains('ms')));
    expect(menuItem('connection')['disabled'], isFalse);
    await transition(const Disconnecting());
    expect(icon(), idle);
    await transition(const Disconnected());
    expect(icon(), idle);
    expect(menuItem('connection')['disabled'], isFalse);
    expect(menuItem('connection')['label'], t.connection.connect);
    expect(menuItem('quit')['disabled'], isFalse);
    vpn.events.add(const Connecting());
    vpn.events.add(const Connected());
    vpn.events.add(const Disconnected());
    await tester.pump(Duration.zero);
    expect(icon(), idle);
    expect(menuItem('connection')['label'], t.connection.connect);
    expect(calls.where((call) => call.method == 'destroy'), isEmpty);
  }, skip: !Platform.isWindows);
}
