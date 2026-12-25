import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/content/audio/audio_progress_bar.dart';
import 'package:fluxdo/widgets/content/audio/discourse_audio_player.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';
import '../../helpers/app_icon_finder.dart';

Widget _wrap(
  Widget child, {
  bool m3e = true,
  Brightness brightness = Brightness.dark,
  ThemeStyle style = ThemeStyle.material,
  double width = 360,
}) {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF4C8DFF),
    brightness: brightness,
  );
  final ink = style.controls == ControlStyle.ink;
  final emphasis = UiEmphasis(
    accent: ink ? scheme.onSurface : scheme.primary,
    selected: ink ? scheme.onSurface : scheme.primary,
  );
  return TranslationProvider(
    child: MaterialApp(
      navigatorKey: navigatorKey,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        extensions: [
          M3eFlags(enabled: m3e),
          UiShapes.standard,
          emphasis,
          style,
        ],
      ),
      home: Scaffold(
        body: Center(
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('加载中显示 LoadingSpinner 且禁用播放与拖动', (tester) async {
    var toggled = 0;
    Duration? seeked;

    await tester.pumpWidget(
      _wrap(
        AudioPlayerCard(
          ready: false,
          hasError: false,
          isPlaying: false,
          isBuffering: true,
          isCompleted: false,
          position: Duration.zero,
          bufferedPosition: Duration.zero,
          duration: null,
          speed: 1.0,
          onTogglePlay: () => toggled++,
          onSeek: (d) => seeked = d,
          onSpeedChanged: (_) {},
        ),
      ),
    );

    expect(find.byType(LoadingSpinner), findsOneWidget);
    expect(find.text('00:00'), findsOneWidget);
    expect(find.text('--:--'), findsOneWidget);

    await tester.tap(find.byType(LoadingSpinner));
    await tester.tap(find.byType(AudioProgressBar));
    await tester.pump();

    expect(toggled, 0);
    expect(seeked, isNull);
  });

  testWidgets('就绪态展示等宽时间与点击跳转', (tester) async {
    var toggled = 0;
    Duration? seeked;

    await tester.pumpWidget(
      _wrap(
        AudioPlayerCard(
          ready: true,
          hasError: false,
          isPlaying: false,
          isBuffering: false,
          isCompleted: false,
          position: Duration.zero,
          bufferedPosition: const Duration(minutes: 4),
          duration: const Duration(minutes: 11, seconds: 52),
          speed: 1.0,
          onTogglePlay: () => toggled++,
          onSeek: (d) => seeked = d,
          onSpeedChanged: (_) {},
        ),
      ),
    );

    expect(findAppIcon(AppIcons.play), findsOneWidget);
    expect(find.text('00:00'), findsOneWidget);
    expect(find.text('11:52'), findsOneWidget);
    expect(find.text('1x'), findsOneWidget);

    final startText = tester.widget<Text>(find.text('00:00'));
    expect(
      startText.style?.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );

    await tester.tap(findAppIcon(AppIcons.play));
    await tester.pump();
    expect(toggled, 1);

    // 点击进度条中点，应提交约一半时长（5:56 = 356s）
    final barRect = tester.getRect(find.byType(AudioProgressBar));
    await tester.tapAt(barRect.center);
    await tester.pump();
    expect(seeked, isNotNull);
    expect(seeked!.inSeconds, closeTo(356, 8));
  });

  testWidgets('拖动进度条期间仅实时预览时间，松手才提交 seek', (tester) async {
    final seeks = <Duration>[];

    await tester.pumpWidget(
      _wrap(
        AudioPlayerCard(
          ready: true,
          hasError: false,
          isPlaying: false,
          isBuffering: false,
          isCompleted: false,
          position: Duration.zero,
          bufferedPosition: const Duration(minutes: 10),
          duration: const Duration(minutes: 10),
          speed: 1.0,
          onTogglePlay: () {},
          onSeek: seeks.add,
          onSpeedChanged: (_) {},
        ),
      ),
    );

    final barRect = tester.getRect(find.byType(AudioProgressBar));
    final gesture = await tester.startGesture(
      Offset(barRect.left + 4, barRect.center.dy),
    );
    await gesture.moveTo(barRect.center);
    await tester.pump();

    // 拖动中尚未调用 onSeek，但左侧时间已更新预览
    expect(seeks, isEmpty);
    expect(find.text('00:00'), findsNothing);

    await gesture.up();
    await tester.pump();

    expect(seeks, hasLength(1));
    expect(seeks.single.inSeconds, closeTo(300, 15));
  });

  testWidgets('播放中 M3E 波浪与经典态在窄屏下均正常渲染且无溢出', (tester) async {
    for (final m3e in [true, false]) {
      await tester.pumpWidget(
        _wrap(
          AudioPlayerCard(
            ready: true,
            hasError: false,
            isPlaying: true,
            isBuffering: false,
            isCompleted: false,
            position: const Duration(hours: 1, minutes: 2, seconds: 3),
            bufferedPosition: const Duration(hours: 1, minutes: 10),
            duration: const Duration(hours: 1, minutes: 12, seconds: 34),
            speed: 1.25,
            onTogglePlay: () {},
            onSeek: (_) {},
            onSpeedChanged: (_) {},
          ),
          m3e: m3e,
          width: 260,
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));

      expect(findAppIcon(AppIcons.pause), findsOneWidget);
      expect(find.text('1:02:03'), findsOneWidget);
      expect(find.text('1:12:34'), findsOneWidget);
      expect(find.text('1.25x'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('播完显示重播图标，错误态支持点击重试', (tester) async {
    var replayed = 0;
    await tester.pumpWidget(
      _wrap(
        AudioPlayerCard(
          ready: true,
          hasError: false,
          isPlaying: false,
          isBuffering: false,
          isCompleted: true,
          position: const Duration(minutes: 3),
          bufferedPosition: const Duration(minutes: 3),
          duration: const Duration(minutes: 3),
          speed: 1.0,
          onTogglePlay: () => replayed++,
          onSeek: (_) {},
          onSpeedChanged: (_) {},
        ),
      ),
    );

    expect(findAppIcon(AppIcons.replay), findsOneWidget);
    await tester.tap(findAppIcon(AppIcons.replay));
    await tester.pump();
    expect(replayed, 1);

    var retried = 0;
    await tester.pumpWidget(
      _wrap(
        AudioPlayerCard(
          ready: false,
          hasError: true,
          isPlaying: false,
          isBuffering: false,
          isCompleted: false,
          position: Duration.zero,
          bufferedPosition: Duration.zero,
          duration: null,
          speed: 1.0,
          onTogglePlay: null,
          onSeek: null,
          onSpeedChanged: null,
          onRetry: () => retried++,
        ),
        brightness: Brightness.light,
        style: const ThemeStyle(
          surfaces: SurfaceStyle.raised,
          controls: ControlStyle.ink,
        ),
      ),
    );

    expect(findAppIcon(AppIcons.error), findsOneWidget);
    await tester.tap(find.text(S.current.mediaPlayer_tapToRetry));
    await tester.pump();
    expect(retried, 1);
  });

  testWidgets('点击倍速胶囊可选择新倍速', (tester) async {
    double? selectedSpeed;

    await tester.pumpWidget(
      _wrap(
        AudioPlayerCard(
          ready: true,
          hasError: false,
          isPlaying: false,
          isBuffering: false,
          isCompleted: false,
          position: Duration.zero,
          bufferedPosition: const Duration(minutes: 2),
          duration: const Duration(minutes: 2),
          speed: 1.0,
          onTogglePlay: () {},
          onSeek: (_) {},
          onSpeedChanged: (s) => selectedSpeed = s,
        ),
      ),
    );

    await tester.tap(find.text('1x'));
    await tester.pumpAndSettle();

    expect(find.text('1.5x'), findsOneWidget);
    await tester.tap(find.text('1.5x'));
    await tester.pumpAndSettle();

    expect(selectedSpeed, 1.5);
  });
}
