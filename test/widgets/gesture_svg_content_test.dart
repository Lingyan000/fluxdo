import 'package:common_ui/common_ui.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _ProbeProvider extends ImageProvider<_ProbeProvider> {
  int resolves = 0;
  final Object error = Object();
  @override
  Future<_ProbeProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);
  @override
  ImageStreamCompleter loadImage(
    _ProbeProvider key,
    ImageDecoderCallback decode,
  ) {
    resolves++;
    return OneFrameImageStreamCompleter(Future<ImageInfo>.error(error));
  }
}

void main() {
  testWidgets('已知矢量直接展示，两个位图 provider 均不发起请求', (tester) async {
    final main = _ProbeProvider();
    final placeholder = _ProbeProvider();
    final controller = ImageGestureController();
    await tester.pumpWidget(
      AppWindow(
        home: GestureImageView(
          image: main,
          placeholder: placeholder,
          controller: controller,
          contentBuilder: (_, _) => const Text('矢量内容'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('矢量内容'), findsOneWidget);
    expect(main.resolves, 0);
    expect(placeholder.resolves, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('未知格式兜底接到原异常，可复用其中已经下载的字节', (tester) async {
    final provider = _ProbeProvider();
    final controller = ImageGestureController();
    Object? seen;
    await tester.pumpWidget(
      AppWindow(
        home: GestureImageView(
          image: provider,
          controller: controller,
          decodeFallbackBuilder: (_, _, error) {
            seen = error;
            return const Text('兜底');
          },
        ),
      ),
    );
    await tester.pump();
    expect(find.text('兜底'), findsOneWidget);
    expect(seen, same(provider.error));
    expect(provider.resolves, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
