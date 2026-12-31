import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/widgets/common/animated_avatar_overlay.dart';
import 'package:fluxdo/widgets/common/cached_image.dart';
import 'package:fluxdo/widgets/common/category_tile.dart';
import 'package:fluxdo/widgets/common/smart_avatar.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/lazy_image.dart';
import 'package:fluxdo/widgets/content/discourse_image.dart';
import 'package:native_animated_image/native_animated_image.dart';

const _url = 'https://example.invalid/avatar.gif';
const _delay = Duration(milliseconds: 40);

// 使用插件的流式路径和真实定时器逻辑。只替换引擎解码器，测试不依赖
// 平台动态库，取帧次数也能覆盖仍未交给 Image 的预取。
class _Binding extends AutomatedTestWidgetsFlutterBinding {
  int loads = 0;
  int frames = 0;

  @override
  Future<ui.Codec> instantiateImageCodecWithSize(
    ui.ImmutableBuffer buffer, {
    ui.TargetImageSizeCallback? getTargetSize,
  }) async {
    buffer.dispose();
    loads++;
    return _Codec(this);
  }
}

class _Codec implements ui.Codec {
  _Codec(this.binding);
  final _Binding binding;

  @override
  int get frameCount => 2;
  @override
  int get repetitionCount => -1;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(1 + binding.frames++ % 2, 1);
    picture.dispose();
    return _Frame(image);
  }

  @override
  void dispose() {}
}

class _Frame implements ui.FrameInfo {
  _Frame(this.image);
  @override
  final ui.Image image;
  @override
  Duration get duration => _delay;
}

void main() {
  final binding = _Binding();

  ImageStream prepare({int? height}) {
    binding.loads = binding.frames = 0;
    // 2048 × 2048 的 GIF 头让插件选用引擎流式解码。与头像共享缓存键。
    final provider = NativeAnimatedImageProvider.fromBytesProvider(
      tag: _url,
      loader: () async =>
          Uint8List.fromList([...'GIF89a'.codeUnits, 0, 8, 0, 8]),
    );
    final key = height == null
        ? provider
        : provider.fitStaticImage(width: 32, height: height);
    addTearDown(key.evict);
    return key.resolve(ImageConfiguration.empty);
  }

  for (final (name, height, child) in <(String, int?, Widget)>[
    (
      '正文',
      4096,
      LazyImage(
        imageProvider: discourseImageProvider(_url),
        width: 32,
        height: 32,
        heroTag: 'body',
      ),
    ),
    ('签名', 32, const DiscourseImage(url: _url, width: 32, height: 32)),
    ('缓存图', null, const CachedImage(url: _url, width: 32, height: 32)),
    (
      '分类标志',
      null,
      CategoryIcon(
        category: Category(
          id: 1,
          name: 'test',
          color: '222222',
          textColor: 'ffffff',
          slug: 'test',
          uploadedLogo: _url,
        ),
        size: 32,
        color: const Color(0xff222222),
      ),
    ),
  ]) {
    testWidgets('$name 动图隐藏时只取首帧，再次显示接续同一条流', (tester) async {
      prepare(height: height);
      final row = GlobalKey();
      Future<void> show(bool visible) async {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(800, 600)),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Center(
                child: RepaintBoundary(
                  key: row,
                  child: Offstage(offstage: !visible, child: child),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await show(false);
      await tester.pump(_delay * 5);
      expect(binding.frames, 1);
      await show(true);
      final parent = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(row),
      );
      parent.debugResetMetrics();
      final playing = binding.frames;
      await tester.pump(_delay * 5);
      expect(binding.frames, playing + 5);
      expect(
        parent.debugAsymmetricPaintCount + parent.debugSymmetricPaintCount,
        0,
        reason: '动图换帧不应重绘整行',
      );
      await show(false);
      final paused = binding.frames;
      await tester.pump(_delay * 5);
      expect(binding.frames, paused);
      await show(true);
      await tester.pump(_delay);
      expect(binding.frames, greaterThan(paused));
      expect(binding.loads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('缓存区只准备首帧，头像露出一部分即播放，完全离屏暂停，滚回复用解码器', (tester) async {
    prepare();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final ready = <bool>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox.square(
            dimension: 100,
            child: ListView(
              controller: controller,
              children: [
                const SizedBox(height: 150),
                SizedBox(
                  height: 100,
                  child: Center(
                    child: SizedBox.square(
                      dimension: 32,
                      child: AnimatedAvatarOverlay(
                        url: _url,
                        onReadyChanged: ready.add,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 300),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(_delay * 4);
    expect(ready, [true]);
    expect(binding.frames, 1);

    Future<void> jump(double offset) async {
      controller.jumpTo(offset);
      await tester.pump();
      await tester.pump();
    }

    await jump(80); // 卡片顶部已进屏，头像仍完全被裁掉。
    await tester.pump(_delay * 4);
    expect(binding.frames, 1);
    await jump(85); // 露出 1 像素。
    final partial = binding.frames;
    await tester.pump(_delay);
    expect(binding.frames, partial + 1);
    await jump(270);
    final paused = binding.frames;
    await tester.pump(_delay * 4);
    expect(binding.frames, paused);
    await jump(140);
    await tester.pump(_delay);
    expect(binding.frames, greaterThan(paused));
    expect(binding.loads, 1);
    expect(ready, [true]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('共享动图仅在最后一个可见头像离开时暂停，遵循上层 TickerMode', (tester) async {
    Future<void> show({
      bool first = true,
      bool second = true,
      bool enabled = true,
    }) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: TickerMode(
            enabled: enabled,
            child: Row(
              children: [
                Offstage(
                  offstage: !first,
                  child: const SizedBox.square(
                    dimension: 32,
                    child: AnimatedAvatarOverlay(url: _url),
                  ),
                ),
                Offstage(
                  offstage: !second,
                  child: const SmartAvatar(imageUrl: _url, radius: 16),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
    }

    prepare();
    await show();
    final initial = binding.frames;
    await tester.pump(_delay);
    expect(binding.frames, initial + 1);
    await show(first: false);
    await tester.pump(_delay);
    expect(binding.frames, initial + 2);
    await show(first: false, second: false);
    await tester.pump(_delay * 5);
    expect(binding.frames, initial + 2);
    await show(enabled: false);
    await tester.pump(_delay * 5);
    expect(binding.frames, initial + 2);
    await show();
    await tester.pump(_delay);
    expect(binding.frames, greaterThan(initial + 2));
    expect(binding.loads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('应用隐藏期间不继续取帧，恢复时只启动一次，卸载后没有待恢复回调', (tester) async {
    final stream = prepare();
    final listener = ImageStreamListener((info, _) => info.dispose());
    stream.addListener(listener);
    await tester.pump();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final before = binding.frames;
    await tester.pump(_delay);
    final visible = binding.frames;
    expect(visible, before + 1);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(_delay * 5);
    expect(binding.frames, visible);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(_delay);
    expect(binding.frames, visible + 2);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(_delay);
    expect(binding.transientCallbackCount, 1);
    stream.removeListener(listener);
    expect(binding.transientCallbackCount, 0);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(_delay * 4);
    expect(binding.frames, visible + 2);
  });
}
