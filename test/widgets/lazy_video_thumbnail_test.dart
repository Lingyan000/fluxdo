import 'dart:async';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/services/cover_resize_image.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/iframe_builder.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/lazy_video_builder.dart';
import 'package:html/parser.dart' as html;

class _Poster extends ImageProvider<_Poster> {
  final frame = Completer<ImageInfo>();

  @override
  Future<_Poster> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Poster key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(frame.future);
}

void main() {
  testWidgets('视频封面按显示尺寸解码，新图分帧上屏，回滑命中缓存直接显示', (tester) async {
    final poster = _Poster();
    CoverResizeImage.debugProviderResolver = (_) => poster;
    addTearDown(() => CoverResizeImage.debugProviderResolver = null);
    final element = html
        .parseFragment('''
      <div class="lazy-video-container" data-provider-name="youtube" data-video-id="example">
        <img src="https://example.test/preview.jpg">
      </div>
    ''')
        .children
        .single;
    final page = AppWindow(
      home: MediaQuery(
        data: const MediaQueryData(devicePixelRatio: 2),
        child: Center(
          child: SizedBox(
            width: 320,
            child: Builder(
              builder: (context) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < 2; i++)
                    buildLazyVideo(
                      context: context,
                      theme: FluxTheme.of(context),
                      element: element,
                    )!,
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(page);
    final images = find.byType(Image);
    expect(images, findsNWidgets(2));
    final first = tester.widget<Image>(images.first);
    final provider = first.image as CoverResizeImage;
    expect(provider.minWidth, 640);
    expect(provider.minHeight, 360);
    expect(first.fit, BoxFit.cover);
    expect(tester.getSize(images.first), const Size(320, 180));
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder);
    final picture = recorder.endRecording();
    poster.frame.complete(ImageInfo(image: picture.toImageSync(1, 1)));
    picture.dispose();
    await tester.idle();
    await tester.pump();
    expect(find.byType(RawImage), findsOneWidget);
    expect(tester.getSize(images.last), const Size(320, 180));
    await tester.pump();
    expect(find.byType(RawImage), findsNWidgets(2));
    expect(find.byType(IframeWidget), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(page);
    expect(find.byType(RawImage), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
    await provider.evict();
  });
}
