import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/widgets/content/audio/audio_progress_bar.dart';
import 'package:fluxdo/widgets/media_player/controls/media_progress_bar.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

void main() {
  const duration = Duration(minutes: 2);
  const position = Duration(seconds: 30);
  for (final audio in [true, false]) {
    testWidgets('${audio ? '音频' : '视频'}波浪跟随系统动效设置，静止时仍可定位', (tester) async {
      final seeks = <Duration>[];
      final bar = audio
          ? AudioProgressBar(
              position: position,
              duration: duration,
              isPlaying: true,
              activeColor: FluxSwatches.white,
              trackColor: FluxSwatches.grey,
              bufferColor: FluxSwatches.black,
              onSeek: seeks.add,
            )
          : MediaProgressBar(
              value: const VideoPlayerValue(
                duration: duration,
                position: position,
                isPlaying: true,
                isInitialized: true,
              ),
              onSeek: seeks.add,
            );

      Future<void> pump(MediaQueryData data) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: data,
              child: Center(child: SizedBox(width: 300, child: bar)),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
      }

      for (final reduced in const [
        MediaQueryData(reduceMotion: true),
        MediaQueryData(disableAnimations: true),
      ]) {
        await pump(const MediaQueryData());
        expect(tester.hasRunningAnimations, isTrue);
        await pump(reduced);
        expect(tester.hasRunningAnimations, isFalse);
        await tester.tap(find.byWidget(bar));
        await tester.pump();
        expect(seeks.single, const Duration(minutes: 1));
        seeks.clear();
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
