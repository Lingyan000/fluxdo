import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(
    Widget child, {
    bool disableAnimations = false,
    bool reduceMotion = false,
    bool highContrast = false,
    BlurSettings settings = const BlurSettings(),
  }) => BlurSettingsScope(
    settings: settings,
    child: AppWindow(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: disableAnimations,
          reduceMotion: reduceMotion,
          highContrast: highContrast,
        ),
        child: child!,
      ),
      home: FluxScaffold(body: Center(child: child)),
    ),
  );

  List<ImageFiltered> activeBlurFilters(WidgetTester tester) => tester
      .widgetList<ImageFiltered>(find.byType(ImageFiltered))
      .where((w) => w.enabled)
      .toList();

  testWidgets('静止态关闭 ImageFiltered，切换过程中开启并在结束后恢复关闭', (tester) async {
    await tester.pumpWidget(
      host(
        const BlurReplaceSwitcher(
          preset: BlurTransitionPreset.micro,
          child: Text('A', key: ValueKey('a')),
        ),
      ),
    );
    expect(activeBlurFilters(tester), isEmpty);

    await tester.pumpWidget(
      host(
        const BlurReplaceSwitcher(
          preset: BlurTransitionPreset.micro,
          child: Text('B', key: ValueKey('b')),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(activeBlurFilters(tester), isNotEmpty);

    await tester.pumpAndSettle();
    expect(activeBlurFilters(tester), isEmpty);
    expect(find.text('B'), findsOneWidget);
  });

  testWidgets('disableAnimations 与 reduceMotion 均退化为纯淡入且不启用模糊', (tester) async {
    for (final mode in const [(true, false), (false, true)]) {
      await tester.pumpWidget(
        host(
          const BlurReplaceSwitcher(
            preset: BlurTransitionPreset.content,
            child: Text('one', key: ValueKey(1)),
          ),
          disableAnimations: mode.$1,
          reduceMotion: mode.$2,
        ),
      );
      await tester.pumpWidget(
        host(
          const BlurReplaceSwitcher(
            preset: BlurTransitionPreset.content,
            child: Text('two', key: ValueKey(2)),
          ),
          disableAnimations: mode.$1,
          reduceMotion: mode.$2,
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(ImageFiltered), findsNothing);
      expect(find.byType(FadeTransition), findsWidgets);
      await tester.pumpAndSettle();
      expect(find.text('two'), findsOneWidget);
    }
  });

  testWidgets('关闭应用模糊或启用高对比度时关闭模糊滤镜但仍完成切换', (tester) async {
    for (final cfg in const [
      (BlurSettings(enabled: false), false),
      (BlurSettings(enabled: true), true),
    ]) {
      await tester.pumpWidget(
        host(
          const BlurReplaceSwitcher(
            preset: BlurTransitionPreset.content,
            layoutBuilder: BlurReplaceSwitcher.topLayoutBuilder,
            child: Text('loading', key: ValueKey('loading')),
          ),
          settings: cfg.$1,
          highContrast: cfg.$2,
        ),
      );
      await tester.pumpWidget(
        host(
          const BlurReplaceSwitcher(
            preset: BlurTransitionPreset.content,
            layoutBuilder: BlurReplaceSwitcher.topLayoutBuilder,
            child: Text('done', key: ValueKey('done')),
          ),
          settings: cfg.$1,
          highContrast: cfg.$2,
        ),
      );
      await tester.pump(const Duration(milliseconds: 80));
      expect(activeBlurFilters(tester), isEmpty);
      await tester.pumpAndSettle();
      expect(find.text('done'), findsOneWidget);
    }
  });

  testWidgets('淡入放在滤镜外，缩放无需第二次过滤，越界进度不触发模糊或重建内容', (tester) async {
    final controller = AnimationController.unbounded(vsync: const TestVSync());
    addTearDown(controller.dispose);
    var builds = 0;
    await tester.pumpWidget(
      host(
        BlurFadeTransition(
          animation: controller,
          initialScale: .9,
          child: Builder(
            builder: (_) {
              builds++;
              return const Text('content');
            },
          ),
        ),
      ),
    );
    final root = find.byType(BlurFadeTransition);
    final fade = find.descendant(
      of: root,
      matching: find.byType(FadeTransition),
    );
    final transform = find.descendant(
      of: fade,
      matching: find.byType(Transform),
    );
    expect(
      find.descendant(of: transform, matching: find.byType(ImageFiltered)),
      findsOneWidget,
    );
    for (final t in [-.1, .5, .95, 1.0, 1.1]) {
      controller.value = t;
      await tester.pump();
      final scale = tester.widget<Transform>(transform);
      expect(scale.filterQuality, isNull);
      final expected = t > 0 && t < 1 ? .9 + .1 * t : 1.0;
      expect(scale.transform.entry(0, 0), closeTo(expected, .0001));
      expect(activeBlurFilters(tester), hasLength(t == .5 ? 1 : 0));
      expect(builds, 1);
    }
  });

  testWidgets('BlurFadeTransition 在动画完成后保持静态零模糊且不触发 reparent 丢失状态', (
    tester,
  ) async {
    final controller = AnimationController(
      vsync: const TestVSync(),
      duration: const Duration(milliseconds: 200),
      value: 0.0,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      host(
        BlurFadeTransition(
          animation: controller,
          preset: BlurTransitionPreset.overlay,
          child: const _StatefulProbe(),
        ),
      ),
    );
    final initialState = tester.state<_StatefulProbeState>(
      find.byType(_StatefulProbe),
    );

    controller.value = 0.35;
    await tester.pump();
    expect(activeBlurFilters(tester), hasLength(1));
    expect(
      identical(
        tester.state<_StatefulProbeState>(find.byType(_StatefulProbe)),
        initialState,
      ),
      isTrue,
    );

    controller.value = 1.0;
    await tester.pump();
    expect(activeBlurFilters(tester), isEmpty);
    expect(
      identical(
        tester.state<_StatefulProbeState>(find.byType(_StatefulProbe)),
        initialState,
      ),
      isTrue,
    );
  });
}

class _StatefulProbe extends StatefulWidget {
  const _StatefulProbe();

  @override
  State<_StatefulProbe> createState() => _StatefulProbeState();
}

class _StatefulProbeState extends State<_StatefulProbe> {
  @override
  Widget build(BuildContext context) => const Text('probe');
}
