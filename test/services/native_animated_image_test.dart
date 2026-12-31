import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:native_animated_image/native_animated_image.dart';

void main() {
  testWidgets('同批动图跨尺寸共享原生帧，独立推进，解码完成后不保留字节任务', (tester) async {
    try {
      NativeAnimatedImageFfi.instance.version();
    } on ArgumentError {
      markTestSkipped('当前测试宿主未加载原生动图库');
      return;
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      final gif = img.Image(width: 8, height: 8);
      img.fill(gif, color: img.ColorRgb8(255, 0, 0));
      gif.addFrame(
        img.fill(
          img.Image(width: 8, height: 8),
          color: img.ColorRgb8(0, 0, 255),
        ),
      );
      final bytes = img.encodeGif(gif);

      ImageStream open(int size, Uint8List data) {
        final provider = NativeAnimatedImageProvider.memory(
          data,
          tag: 'same',
        ).fitStaticImage(width: size, height: size);
        addTearDown(provider.evict);
        return provider.resolve(ImageConfiguration.empty);
      }

      // 每次只接收一帧，忽略重新监听时的同步回放。
      Future<ImageInfo> next(ImageStream stream) {
        final result = Completer<ImageInfo>();
        late final ImageStreamListener listener;
        listener = ImageStreamListener((info, sync) {
          if (sync) {
            info.dispose();
            return;
          }
          stream.removeListener(listener);
          addTearDown(info.dispose);
          result.complete(info);
        }, onError: result.completeError);
        stream.addListener(listener);
        return result.future.timeout(const Duration(seconds: 5));
      }

      final a = open(2, bytes);
      final b = open(4, bytes);
      final other = open(6, Uint8List.fromList(bytes));
      final first = await Future.wait([next(a), next(b), next(other)]);
      expect(first[0].image.isCloneOf(first[1].image), isTrue);
      expect(first[0].image.isCloneOf(first[2].image), isFalse);
      final second = await next(a);
      expect(second.image.isCloneOf(first[0].image), isFalse);
      expect(second.image.isCloneOf((await next(b)).image), isTrue);
      final fresh = await next(open(8, bytes));
      expect(fresh.image.isCloneOf(first[0].image), isFalse);
    });
  });
}
