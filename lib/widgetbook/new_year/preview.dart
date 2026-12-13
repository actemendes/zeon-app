// Design study. No account, subscription, connection service or preferences.
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widget_previews.dart';
import 'package:zeon/core/theme/app_theme.dart';
import 'package:zeon/core/theme/app_theme_mode.dart';
import 'package:zeon/features/button_appearance/widget/custom_vpn_button.dart';
import 'package:zeon/features/connection/model/connection_status.dart';
import 'package:zeon/features/home/model/main_vpn_button_state.dart';
import 'package:zeon/features/home/widget/home_connection_layout.dart';
import 'package:zeon/features/home/widget/new_year/bauble.dart';
import 'package:zeon/features/home/widget/new_year/new_year_scene.dart';
import 'package:zeon/features/home/widget/world_map_background.dart';
import 'package:zeon/features/proxy/widget/proxy_quality_indicator.dart';
import 'package:zeon/gen/translations_ru.g.dart';
import 'package:zeon/widgetbook/new_year/aurora.dart';
import 'package:zeon/widgetbook/new_year/cabin.dart';
import 'package:zeon/widgetbook/new_year/scene.dart';

const phoneSize = Size(393, 830);

@Preview(name: 'Северное сияние', group: 'ZEON · Новый год', size: phoneSize)
Widget northPreview() => const WinterPreview(style: WinterStyle.north);

@Preview(name: 'Тёплый дом', group: 'ZEON · Новый год', size: phoneSize)
Widget cabinPreview() => const WinterPreview(style: WinterStyle.hearth);

@Preview(name: 'Ёлочный шар', group: 'ZEON · Новый год', size: phoneSize)
Widget jewelPreview() => const WinterPreview(style: WinterStyle.jewel);

@Preview(name: 'Три состояния кнопки', group: 'ZEON · Новый год', size: Size(1000, 920))
Widget statesPreview() => const WinterContactSheet();

// The Flutter preview scaffold hosts ZEON as a package. It prefixes its font
// families, while the original theme refers to them by their local names.
Future<void>? _fonts;
Future<void> _loadFonts(AssetBundle bundle) async {
  for (final family in ['Unbounded', 'Montserrat']) {
    final loader = FontLoader(family);
    for (final weight in [if (family == 'Unbounded') 'Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(bundle.load('assets/fonts/$family-$weight.ttf'));
    }
    await loader.load();
  }
}

final _appearanceCache = <WinterStyle, Future<ButtonAppearance>>{};
Future<ButtonAppearance> previewArt(
  WinterStyle style, [
  AssetBundle? assets,
]) => _appearanceCache.putIfAbsent(style, () async {
  final bundle = assets ?? rootBundle;
  if (kIsWeb) await (_fonts ??= _loadFonts(bundle));
  if (style == WinterStyle.jewel) return baubleAppearance(bundle);
  final source = await bundle.load('assets/images/2x/logo-black_1@2x.png');
  final codec = await ui.instantiateImageCodec(source.buffer.asUint8List(source.offsetInBytes, source.lengthInBytes));
  final mark = (await codec.getNextFrame()).image;
  codec.dispose();
  final pictures = <ButtonPhase, ButtonPicture>{};
  try {
    for (final phase in ButtonPhase.values) {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(3);
      if (style == WinterStyle.hearth) {
        drawCabin(canvas, phase);
      } else {
        drawAurora(canvas, phase);
        final dst = Rect.fromCenter(center: const Offset(120, 105), width: 55, height: 53);
        final src = Rect.fromLTWH(0, 0, mark.width.toDouble(), mark.height.toDouble());
        canvas.drawImageRect(
          mark,
          src,
          dst.shift(const Offset(0, 2)),
          Paint()
            ..colorFilter = const ColorFilter.mode(Color(0x99051113), BlendMode.srcIn)
            ..imageFilter = ui.ImageFilter.blur(sigmaX: 4, sigmaY: 4),
        );
        final ink = Paint()..filterQuality = FilterQuality.high;
        if (phase == ButtonPhase.idle) {
          ink.colorFilter = const ColorFilter.mode(Color(0xffe6f6fc), BlendMode.srcIn);
        }
        canvas.drawImageRect(mark, src, dst, ink);
      }
      final picture = recorder.endRecording();
      final img = await picture.toImage(720, 720);
      picture.dispose();
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (bytes == null) throw StateError('Не удалось отрисовать кнопку');
      pictures[phase] = ButtonPicture(MemoryImage(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)));
    }
  } finally {
    mark.dispose();
  }
  return ButtonAppearance(preset: ButtonPreset.custom, name: style.title, pictures: pictures);
});

ThemeData _graphite() => AppTheme(AppThemeMode.dark, 'Montserrat').darkTheme(null);

class WinterPreview extends StatefulWidget {
  const WinterPreview({
    super.key,
    required this.style,
    this.initial = ButtonPhase.connected,
    this.appearance,
    this.still = false,
  });
  final WinterStyle style;
  final ButtonPhase initial;
  final ButtonAppearance? appearance;
  final bool still;
  @override
  State<WinterPreview> createState() => _WinterPreviewState();
}

class _WinterPreviewState extends State<WinterPreview> with SingleTickerProviderStateMixin {
  late ButtonPhase phase = widget.initial;
  late final AnimationController snow = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 34),
    value: .09,
  );
  final face = GlobalKey();
  final t = TranslationsRu();
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.style != WinterStyle.jewel &&
        !widget.still &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.of(context)) {
      if (!snow.isAnimating) snow.repeat();
    } else {
      snow.stop();
    }
  }

  @override
  void dispose() {
    snow.dispose();
    super.dispose();
  }

  void advance() => setState(() => phase = ButtonPhase.values[(phase.index + 1) % 3]);
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: _graphite(),
      home: Builder(
        builder: (ctx) {
          if (widget.appearance != null) return screen(ctx, widget.appearance!);
          return FutureBuilder<ButtonAppearance>(
            future: previewArt(widget.style, DefaultAssetBundle.of(ctx)),
            builder: (c, snap) {
              if (snap.hasError) return const Center(child: Text('Ошибка отрисовки'));
              if (!snap.hasData) return const SizedBox.shrink();
              return screen(c, snap.requireData);
            },
          );
        },
      ),
    );
  }

  Widget screen(BuildContext context, ButtonAppearance appearance) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final state = MainVpnButtonState.fromLegacyConnectionStatus(switch (phase) {
      ButtonPhase.idle => const Disconnected(),
      ButtonPhase.connecting => const Connecting(),
      ButtonPhase.connected => const Connected(),
    });
    final label = state.present(t).label.replaceAll('\n', ' ');
    final connected = phase == ButtonPhase.connected;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 600;
    final nav = [
      (Icons.person_rounded, t.pages.profileDetails.title),
      (Icons.power_settings_new_rounded, t.pages.home.title),
      (Icons.settings_rounded, t.pages.settings.title),
    ];
    final status = Container(
      decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(64)),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 14,
        runSpacing: 6,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(shape: BoxShape.circle, color: connected ? cs.primary : cs.onSurfaceVariant),
              ),
              const SizedBox(width: 9),
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Montserrat',
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                    height: 1.5,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
          if (connected)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 28,
                  height: 16,
                  child: QualityBars(healthScore: 96, success: true, activeColor: cs.primary),
                ),
                const SizedBox(width: 6),
                Text(
                  '42 ms',
                  style: TextStyle(
                    fontFamily: 'Montserrat',
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: cs.onSurface,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
    final picker = DecoratedBox(
      decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(Icons.auto_awesome_rounded, size: 22, color: cs.onSurfaceVariant),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                t.pages.proxies.autoSelection,
                style: theme.textTheme.labelLarge?.copyWith(color: cs.onSurfaceVariant, fontWeight: FontWeight.w700),
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 19, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
    final body = LayoutBuilder(
      builder: (context, bounds) {
        final compact = wide && bounds.maxHeight < 520;
        final diameter = compact ? (bounds.maxHeight < 340 ? 140.0 : 180.0) : 230.0;
        final jewel = widget.style == WinterStyle.jewel;
        final button = SizedBox.square(
          key: face,
          dimension: diameter,
          child: CustomVpnButton(
            phase: phase,
            diameter: diameter,
            appearance: appearance,
            animate: !widget.still && !MediaQuery.disableAnimationsOf(context),
            semanticsLabel: '$label. Показать следующее состояние',
            onPressed: advance,
          ),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            WorldMapBackground(state: state, buttonKey: face),
            if (jewel)
              NewYearScene(phase: phase, diameter: diameter, compact: compact, still: widget.still)
            else
              IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(painter: WinterScene(widget.style, phase, snow, diameter, compact)),
                ),
              ),
            SingleChildScrollView(
              child: HomeConnectionLayout(
                viewportHeight: bounds.maxHeight,
                desktop: wide,
                compact: compact,
                header: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${t.pages.home.internet} ${t.pages.home.forYou}'.toUpperCase(),
                            style: TextStyle(
                              fontFamily: 'Unbounded',
                              fontSize: wide ? 18 : 14,
                              fontWeight: FontWeight.w400,
                              height: 1.15,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'ZEON',
                            style: TextStyle(
                              fontFamily: 'Unbounded',
                              fontSize: wide ? 22 : 20,
                              fontWeight: FontWeight.w700,
                              height: 1.15,
                              color: cs.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Сначала',
                      style: IconButton.styleFrom(
                        fixedSize: const Size.square(48),
                        backgroundColor: cs.surface,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      onPressed: () => setState(() => phase = ButtonPhase.idle),
                      icon: Icon(Icons.refresh_rounded, size: 22, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
                dial: jewel
                    ? NewYearDial(diameter: diameter, viewportHeight: bounds.maxHeight, compact: compact, child: button)
                    : button,
                status: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    status,
                    if (wide && connected) ...[const SizedBox(height: 12), picker],
                  ],
                ),
                footer: connected && !wide ? picker : const SizedBox.shrink(),
              ),
            ),
          ],
        );
      },
    );
    return Scaffold(
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: 0,
                  extended: width > 1050,
                  destinations: [
                    nav[1],
                    nav[2],
                    nav[0],
                    (Icons.info_rounded, t.pages.about.title),
                  ].map((e) => NavigationRailDestination(icon: Icon(e.$1), label: Text(e.$2))).toList(),
                ),
                Expanded(child: body),
              ],
            )
          : body,
      bottomNavigationBar: wide
          ? null
          : ClipRRect(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(34)),
              child: NavigationBar(
                selectedIndex: 1,
                destinations: nav.map((e) => NavigationDestination(icon: Icon(e.$1), label: e.$2)).toList(),
              ),
            ),
    );
  }
}

class WinterContactSheet extends StatelessWidget {
  const WinterContactSheet({super.key, this.art});
  final List<ButtonAppearance>? art;
  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: _graphite(),
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: art != null
          ? grid(art!)
          : FutureBuilder<List<ButtonAppearance>>(
              future: Future.wait(WinterStyle.values.map((style) => previewArt(style, DefaultAssetBundle.of(context)))),
              builder: (context, s) {
                if (s.hasError) return const Center(child: Text('Ошибка отрисовки'));
                return s.hasData ? grid(s.requireData) : const SizedBox.shrink();
              },
            ),
    ),
  );
  Widget grid(List<ButtonAppearance> data) => FittedBox(
    child: SizedBox(
      width: 1000,
      height: 920,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(40, 32, 40, 26),
        child: Column(
          children: [
            const Row(
              children: [
                Text(
                  'ZEON',
                  style: TextStyle(fontFamily: 'Unbounded', fontSize: 22, fontWeight: FontWeight.w800),
                ),
                Spacer(),
                Text(
                  'Графит    /    Новый год',
                  style: TextStyle(
                    fontFamily: 'Montserrat',
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    color: Color(0xffb1b8c2),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 36),
            Row(
              children: [
                for (final item in data)
                  Expanded(
                    child: Text(
                      item.name,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontFamily: 'Unbounded', fontSize: 19, fontWeight: FontWeight.w600),
                    ),
                  ),
              ],
            ),
            for (final phase in ButtonPhase.values)
              Expanded(
                child: Row(
                  children: [
                    for (final item in data)
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            CustomVpnButton(
                              phase: phase,
                              appearance: item,
                              diameter: 204,
                              animate: false,
                              semanticsLabel: phase.name,
                              onPressed: () {},
                            ),
                            const SizedBox(height: 9),
                            Text(
                              ['Отключено', 'Подключение', 'Подключено'][phase.index],
                              style: TextStyle(
                                fontFamily: 'Montserrat',
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: phase == ButtonPhase.connected ? zeonGreen : const Color(0xffb1b8c2),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
