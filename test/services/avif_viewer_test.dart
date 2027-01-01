import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_avif_platform_interface/flutter_avif_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/android_avif_decoder.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/image_region_decoder.dart';

// 160 × 4800 的静态 AVIF，左上角 64 × 2304 为黑色，其余为白色。
const _avif =
    'AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUIAAAD5bWV0YQAAAAAAAAAvaGRscgAA'
    'AAAAAAAAcGljdAAAAAAAAAAAAAAAAFBpY3R1cmVIYW5kbGVyAAAAAA5waXRtAAAAAAABAAAA'
    'Hmlsb2MAAAAARAAAAQABAAAAAQAAASEAAACrAAAAKGlpbmYAAAAAAAEAAAAaaW5mZQIAAAAA'
    'AQAAYXYwMUNvbG9yAAAAAGppcHJwAAAAS2lwY28AAAAUaXNwZQAAAAAAAACgAAASwAAAABBw'
    'aXhpAAAAAAMICAgAAAAMYXYxQ4EQDAAAAAATY29scm5jbHgAAgACAAIAAAAAF2lwbWEAAAAA'
    'AAAAAQABBAECgwQAAACzbWRhdAoHHB8n5X7QBDKfARLgAAAUAAQBxXi3VAfCKIYUO/Ba7bjf'
    '5lgp/2HcVMupLji/f531Ef2urve0ulqW65p/IPFCNAN+O8YFWxR//k7R+vA67YpVGIKWpC/e'
    'b9lpJHCfuYWOMRKGvJt2VpJOcXbvGIYM1FM5XwglBEYltMUrrJkVA2hGs5tpyWAl/nWutqam'
    '56xi8Em3CtVnTKCuq9QFENy7CULr9xvBjcLeYA==';

Future<Size> _preview(ImageProvider provider) async {
  final stream = provider.resolve(ImageConfiguration.empty);
  final size = Completer<Size>();
  final listener = ImageStreamListener((frame, _) {
    size.complete(
      Size(frame.image.width.toDouble(), frame.image.height.toDouble()),
    );
    frame.dispose();
  }, onError: size.completeError);
  stream.addListener(listener);
  try {
    return await size.future;
  } finally {
    stream.removeListener(listener);
    await provider.evict();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bytes = base64Decode(_avif);
  const url = 'data:image/avif;base64,$_avif';
  final viewer = discourseImageProvider(url, staticMaxDimension: 2400);
  final memory = AvifImageProvider.memory(bytes, staticMaxDimension: 2400);

  test('AVIF 静图预览的尺寸和来源参与缓存键，动图上限保持不变', () {
    for (final src in [url, 'https://example.test/file.avif']) {
      final provider = discourseImageProvider(src, staticMaxDimension: 2400);
      expect(provider, isNot(discourseImageProvider(src)));
      expect(
        provider,
        isNot(discourseImageProvider(src, staticMaxDimension: 2048)),
      );
      expect((provider as AvifImageProvider).staticMaxDimension, 2400);
      expect(provider.maxDimension, 2048);
    }
    expect(memory, AvifImageProvider.memory(bytes, staticMaxDimension: 2400));
    expect(
      memory,
      isNot(
        AvifImageProvider.memory(base64Decode(_avif), staticMaxDimension: 2400),
      ),
    );
    expect(
      memory,
      isNot(AvifImageProvider.memory(bytes, staticMaxDimension: 2048)),
    );
  });

  test('无 AVIF 后缀时 Android 原生静图仍按查看器尺寸解码', () async {
    const channel = MethodChannel('com.fluxdo/avif');
    const src = 'https://example.test/long.jpg';
    const bucket = BlobImageCache.originalBucket;
    final root = await Directory.systemTemp.createTemp('viewer-avif-');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() async {
      AndroidAvifDecoder.debugAvailableOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
      await BlobImageCache.configureForTesting();
      await root.delete(recursive: true);
    });
    await BlobImageCache.configureForTesting(root: root);
    await BlobImageCache.write(bucket, src, bytes);
    AndroidAvifDecoder.debugAvailableOverride = true;
    final limits = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      limits.add(call.arguments['maxDim'] as int);
      return {'rgba': Uint8List(4), 'width': 1, 'height': 1};
    });
    final normal = discourseImageProvider(src, bucket: bucket);
    final full = discourseImageProvider(
      src,
      bucket: bucket,
      staticMaxDimension: 7200,
    );
    expect(full, isNot(normal));
    await _preview(normal);
    await _preview(full);
    expect(limits, [2048, 7200]);
    expect(
      discourseImageProvider(src, detectedAvif: true),
      isA<AvifImageProvider>(),
    );
  });

  test(
    '静态 AVIF 预览按屏幕解码，复用原始像素裁切整行和局部列',
    () async {
      // flutter test 没有桌面插件注册器，直接使用当前依赖附带的原生库。
      final os = Platform.operatingSystem;
      final config = File('.dart_tool/package_config.json').absolute;
      final packages =
          jsonDecode(config.readAsStringSync())['packages'] as List;
      final package = packages.singleWhere(
        (p) => p['name'] == 'flutter_avif_$os',
      );
      final root = config.uri.resolve("${package['rootUri']}/");
      final library = Platform.isWindows
          ? 'flutter_avif.dll'
          : 'libflutter_avif.so';
      FlutterAvifPlatform.api = FlutterAvifImpl(
        DynamicLibrary.open(root.resolve('./$os/$library').toFilePath()),
      );
      expect(await _preview(discourseImageProvider(url)), const Size(68, 2048));
      const size = Size(80, 2400);
      expect(await _preview(viewer), size);
      expect(await _preview(memory), size);

      Future<ImageRegionSource?> open(Size preview, {bool active = true}) =>
          ImageRegionSource.open(
            bytes,
            preview: preview,
            isCurrent: () => active,
          );
      expect(await open(size, active: false), isNull);
      expect(await open(const Size(160, 4800)), isNull);
      expect(await open(const Size(2400, 80)), isNull);
      final source = (await open(size))!;
      expect(source.size, const Size(160, 4800));
      for (final visible in [
        const Rect.fromLTRB(0, 0.1, 1, 0.2),
        const Rect.fromLTRB(0.2, 0.45, 0.6, 0.55),
        const Rect.fromLTRB(0, 0.9, 1, 1),
      ]) {
        final request = source.plan(visible)!;
        final image = (await source.decode(request))!;
        addTearDown(image.dispose);
        expect(image.width, request.pixels.width);
        expect(image.height, request.pixels.height);
        final data = (await image.toByteData())!;
        for (final x in [0, image.width - 1]) {
          for (final y in [0, image.height - 1]) {
            final black =
                x + request.pixels.left < 64 && y + request.pixels.top < 2304;
            expect(
              data.getUint8((x + y * image.width) * 4),
              black ? lessThan(16) : greaterThan(240),
            );
          }
        }
      }
    },
    skip: !Platform.isWindows && !Platform.isLinux
        ? '当前测试平台未附带独立的 AVIF 动态库'
        : false,
  );
}
