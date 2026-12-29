import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/theme/scene/theme_scene.dart';
import 'package:fluxdo/widgets/common/theme_decor.dart';
import 'package:fluxdo/widgets/desktop_refresh_indicator.dart';
import 'package:fluxdo/widgets/layout/master_detail_layout.dart';

const _frame = ValueKey('frame');

Widget _host(
  Widget child, {
  ThemeScene? scene = ThemeScene.galaxy,
  bool dial = false,
  bool reduce = false,
  bool disable = false,
  bool visible = true,
  Brightness brightness = Brightness.light,
}) => AppWindow(
  themeAnimationDuration: Duration.zero,
  theme: FluxThemeData.standard(brightness: brightness),
  home: MediaQuery(
    data: MediaQueryData(reduceMotion: reduce, disableAnimations: disable),
    child: TickerMode(
      enabled: visible,
      child: ThemeDecor(
        scene: scene,
        dial: dial,
        child: Center(
          child: RepaintBoundary(key: _frame, child: child),
        ),
      ),
    ),
  ),
);

Future<Uint8List> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return Uint8List.sublistView(bytes!);
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets('刻度加载保留小尺寸和下拉状态，减弱动效时保留静态刻度', (tester) async {
    const group = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FluxSpinner(size: 16),
        AppRefreshProgress(progress: .6, refreshing: false, size: 38),
        AppEmptyIcon(Symbols.notifications_rounded),
      ],
    );
    final rings = find.byType(ThemeLoadingIndicator);
    await tester.pumpWidget(_host(group, scene: null, dial: true));
    expect(tester.widgetList<ThemeLoadingIndicator>(rings).map((w) => w.size), [
      16,
      38,
    ]);
    expect(tester.widget<ThemeLoadingIndicator>(rings.last).pullProgress, .6);
    expect(find.byType(ThemeEmptyIcon), findsNothing);
    expect(find.byIcon(Symbols.notifications_rounded), findsOneWidget);
    final frame = await _pixels(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(listEquals(frame, await _pixels(tester)), isFalse);
    await tester.pumpWidget(
      _host(group, scene: null, dial: true, reduce: true),
    );
    expect(tester.hasRunningAnimations, isFalse);
    expect(rings, findsNWidgets(2));
    expect(tester.widget<ThemeLoadingIndicator>(rings.last).pullProgress, .6);
    await tester.pumpWidget(_host(group, scene: null));
    expect(rings, findsNothing);
    expect(find.byKey(const ValueKey('refresh-pull-progress')), findsOneWidget);
    await tester.pumpWidget(_host(group, scene: ThemeScene.spring, dial: true));
    expect(
      tester.widget<ThemeLoadingIndicator>(rings.first).scene,
      ThemeScene.spring,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('所有主题使用静态点缀，保留同一功能图标，切换明暗及时重绘', (tester) async {
    const icon = AppEmptyIcon(Symbols.notifications_rounded);
    for (final brightness in Brightness.values) {
      final captures = <Uint8List>[];
      for (final scene in ThemeScene.values) {
        await tester.pumpWidget(
          _host(icon, scene: scene, brightness: brightness),
        );
        expect(find.byIcon(Symbols.notifications_rounded), findsOneWidget);
        expect(
          tester.widget<ThemeEmptyIcon>(find.byType(ThemeEmptyIcon)).scene,
          scene,
        );
        final pixels = await _pixels(tester);
        expect(
          captures.any((old) => listEquals(old, pixels)),
          isFalse,
          reason: scene.name,
        );
        captures.add(pixels);
        expect(tester.hasRunningAnimations, isFalse);
      }
    }
    await tester.pumpWidget(_host(icon, scene: null));
    expect(find.byType(ThemeEmptyIcon), findsNothing);
    expect(find.byIcon(Symbols.notifications_rounded), findsOneWidget);
  });

  testWidgets('窄分栏保留详情图标和文案，普通空态、权限和自定义内容分别处理', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var retried = false;
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            const SizedBox(
              width: 116,
              height: 136,
              child: MasterDetailEmptyState(
                icon: Symbols.article_rounded,
                message: '详情',
              ),
            ),
            const FluxEmptyState(
              icon: AppEmptyIcon(Symbols.bookmarks_rounded),
              title: '暂无书签',
              animate: false,
            ),
            FluxEmptyState(
              icon: const Icon(Symbols.lock_rounded),
              title: '受限',
              message: '需要权限',
              action: FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => retried = true,
                child: const Text('重试'),
              ),
              animate: false,
            ),
            const FluxEmptyState(
              icon: SizedBox.square(dimension: 24),
              title: '自定义',
              animate: false,
            ),
          ],
        ),
      ),
    );
    final icons = tester.widgetList<ThemeEmptyIcon>(
      find.byType(ThemeEmptyIcon),
    );
    expect(icons.map((i) => (i.icon, i.detail)), [
      (Symbols.article_rounded, true),
      (Symbols.bookmarks_rounded, false),
    ]);
    expect(find.byIcon(Symbols.lock_rounded), findsOneWidget);
    expect(find.text('需要权限'), findsOneWidget);
    expect(find.text('详情'), findsOneWidget);
    await tester.tap(find.text('重试'));
    expect(retried, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载圆弧实际换帧，减少动态效果、禁用动画和隐藏时停止计时', (tester) async {
    const spinner = FluxSpinner();
    await tester.pumpWidget(_host(spinner));
    expect(tester.getSize(find.byType(FluxSpinner)), const Size.square(48));
    expect(tester.binding.transientCallbackCount, 1);
    final before = await _pixels(tester);
    await tester.pump(const Duration(milliseconds: 255));
    expect(listEquals(before, await _pixels(tester)), isFalse);
    for (final muted in [
      _host(spinner, reduce: true),
      _host(spinner, disable: true),
      _host(spinner, visible: false),
    ]) {
      await tester.pumpWidget(muted);
      expect(tester.hasRunningAnimations, isFalse);
      final still = await _pixels(tester);
      await tester.pump(const Duration(milliseconds: 255));
      expect(listEquals(still, await _pixels(tester)), isTrue);
      await tester.pumpWidget(_host(spinner));
      expect(tester.binding.transientCallbackCount, 1);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('话题列表下拉、松手和收起使用同一个主题图案，不切回实心形状', (tester) async {
    final done = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      _host(
        FluxScaffold(
          body: DesktopRefreshIndicator(
            edgeOffset: 64,
            onRefresh: () {
              calls++;
              return done.future;
            },
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(
                parent: ClampingScrollPhysics(),
              ),
              children: const [SizedBox(height: 1200)],
            ),
          ),
        ),
        scene: ThemeScene.dragonboat,
        brightness: Brightness.dark,
      ),
    );
    final ring = find.byType(ThemeLoadingIndicator);
    final drag = await tester.startGesture(const Offset(200, 150));
    await drag.moveBy(const Offset(0, 20));
    await tester.pump();
    await drag.moveBy(const Offset(0, 50));
    await tester.pump();
    expect(ring, findsOneWidget);
    final state = tester.state(ring);
    void check(Matcher progress) {
      expect(tester.state(ring), same(state));
      expect(find.byType(FluxSpinner), findsNothing);
      final indicator = tester.widget<ThemeLoadingIndicator>(ring);
      expect(indicator.scene, ThemeScene.dragonboat);
      expect(indicator.pullProgress, progress);
    }

    check(inExclusiveRange(0, 1));
    await drag.moveBy(const Offset(0, 60));
    await tester.pump();
    check(equals(1.0));
    expect(calls, 0);
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    check(isNull);
    await tester.pump(const Duration(milliseconds: 200));
    check(isNull);
    expect(calls, 1);
    done.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    check(inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(ring, findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('无插画的刻度刷新保持跟手和越界旋转，松手和收起时延续上一帧的角度', (tester) async {
    Future<Uint8List> draw(double? progress) async {
      await tester.pumpWidget(
        _host(
          AppRefreshProgress(
            progress: progress ?? 1,
            refreshing: progress == null,
            size: 38,
          ),
          scene: null,
          dial: true,
        ),
      );
      return _pixels(tester);
    }

    final partial = await draw(.5);
    expect(tester.hasRunningAnimations, isFalse);
    final full = await draw(1);
    expect(listEquals(partial, full), isFalse);
    expect(listEquals(await draw(1.5), full), isFalse);
    // 刻度正中保持透明。
    expect(full[(19 * 38 + 19) * 4 + 3], 0);
    expect(listEquals(await draw(null), full), isTrue);
    await tester.pump(const Duration(milliseconds: 350));
    final spinning = await _pixels(tester);
    expect(listEquals(spinning, full), isFalse);
    expect(listEquals(await draw(1), spinning), isTrue);
    expect(tester.hasRunningAnimations, isFalse);
  });

  for (final scene in ThemeScene.values) {
    testWidgets('${scene.name} 刷新图案跟手、松手续播、收起停帧，独立于普通加载环', (tester) async {
      Future<Uint8List> draw(double? progress) async {
        await tester.pumpWidget(
          _host(
            AppRefreshProgress(
              size: 38,
              progress: progress ?? 1,
              refreshing: progress == null,
            ),
            scene: scene,
          ),
        );
        return _pixels(tester);
      }

      final partial = await draw(.5);
      final full = await draw(1);
      expect(listEquals(partial, full), isFalse);
      // 超过阈值后图案仍然保持原来的方向。
      expect(listEquals(await draw(1.5), full), isTrue);
      expect(tester.hasRunningAnimations, isFalse);
      expect(listEquals(await draw(null), full), isTrue);
      await tester.pump(const Duration(milliseconds: 360));
      final waiting = await _pixels(tester);
      expect(listEquals(waiting, full), isFalse);
      expect(listEquals(await draw(1), waiting), isTrue);
      expect(listEquals(await draw(.3), waiting), isTrue);
      expect(tester.hasRunningAnimations, isFalse);
      expect(listEquals(await draw(.5), partial), isTrue);
      expect(listEquals(await draw(null), full), isTrue);

      // 即使场景、尺寸和不定进度都相同，行内加载也不使用刷新图案。
      await tester.pumpWidget(
        _host(const FluxSpinner(size: 38), scene: scene),
      );
      expect(listEquals(full, await _pixels(tester)), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('${scene.name} 刷新在减少动态、停用动画或隐藏时静止', (tester) async {
      const refresh = AppRefreshProgress(progress: 1, refreshing: true);
      for (final host in [
        _host(refresh, scene: scene, reduce: true),
        _host(refresh, scene: scene, disable: true),
        _host(refresh, scene: scene, visible: false),
      ]) {
        await tester.pumpWidget(_host(refresh, scene: scene));
        await tester.pump(const Duration(milliseconds: 250));
        final beforePause = await _pixels(tester);
        await tester.pumpWidget(host);
        expect(tester.hasRunningAnimations, isFalse);
        final frame = await _pixels(tester);
        expect(listEquals(frame, beforePause), isTrue);
        expect(frame.any((byte) => byte != 0), isTrue);
        await tester.pump(const Duration(milliseconds: 250));
        expect(listEquals(frame, await _pixels(tester)), isTrue);
        await tester.pumpWidget(_host(refresh, scene: scene));
        expect(listEquals(frame, await _pixels(tester)), isTrue);
        await tester.pump(const Duration(milliseconds: 250));
        expect(listEquals(frame, await _pixels(tester)), isFalse);
      }
      await tester.pumpWidget(_host(refresh, scene: null));
      expect(find.byType(ThemeLoadingIndicator), findsNothing);
      expect(find.byType(FluxSpinner), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('行内尺寸、分页占位和确定进度保持原样，所有场景下拉时保留主题图案', (tester) async {
    const color = Color(0xff668822);
    Widget group(bool refreshing) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const FluxSpinner.standard(),
        const FluxSpinner(size: 16, color: color),
        const FluxSpinner(size: 18, progress: .7),
        AppRefreshProgress(
          progress: .5,
          refreshing: refreshing,
          size: 38,
          color: color,
        ),
      ],
    );
    for (final scene in ThemeScene.values) {
      await tester.pumpWidget(_host(group(false), scene: scene));
      await tester.pump(const Duration(milliseconds: 200));
      final items = tester.widgetList<ThemeLoadingIndicator>(
        find.byType(ThemeLoadingIndicator),
      );
      expect(items.map((i) => i.size), [48, 16, 38]);
      expect(items.elementAt(1).color, color);
      expect(items.last.pullProgress, .5);
      expect(items.last.scene, scene);
      expect(items.last.color, color);
      expect(find.byKey(const ValueKey('refresh-pull-progress')), findsNothing);
      await tester.pumpWidget(_host(group(true), scene: scene));
      await tester.pump(const Duration(milliseconds: 200));
      final refresh = tester
          .widgetList<ThemeLoadingIndicator>(find.byType(ThemeLoadingIndicator))
          .last;
      expect(refresh.size, 38);
      expect(refresh.color, color);
      expect(refresh.scene, scene);
      expect(refresh.pullProgress, isNull);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(_host(group(false), scene: null));
    expect(find.byType(ThemeLoadingIndicator), findsNothing);
    expect(find.byKey(const ValueKey('refresh-pull-progress')), findsOneWidget);
    final pull = tester.widget<FluxSpinner>(
      find.byKey(const ValueKey('refresh-pull-progress')),
    );
    expect(pull.progress, .5);
    expect(pull.size, 38);
    expect(pull.color, color);
    await tester.pumpWidget(_host(const FluxSpinner(progress: .8)));
    await tester.pumpAndSettle();
    expect(find.byType(ThemeLoadingIndicator), findsNothing);
    expect(
      tester.widget<FluxSpinner>(find.byType(FluxSpinner)).progress,
      .8,
    );
    await tester.pumpWidget(_host(const FluxSpinner(), scene: null));
    expect(find.byType(ThemeLoadingIndicator), findsNothing);
    expect(find.byType(FluxCircularProgress), findsNothing);
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
