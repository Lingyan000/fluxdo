import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/image_stream_lifecycle.dart';
import 'package:fluxdo/services/prepared_svg.dart';
import 'package:fluxdo/services/static_svg_cache.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';
import 'package:fluxdo/services/svg_resvg_service.dart';
import 'package:fluxdo/utils/image_tool_bytes.dart';
import 'package:fluxdo/widgets/common/flair_badge.dart';
import 'package:fluxdo/widgets/common/image_capture_scope.dart';
import 'package:fluxdo/widgets/common/smart_avatar.dart';
import 'package:fluxdo/widgets/common/static_svg_image.dart';
import 'package:fluxdo/widgets/content/animated_svg_view.dart';
import 'package:fluxdo/widgets/content/svg_view.dart';
import 'package:fluxdo/widgets/topic/painted_topic_card.dart';
import 'package:jovial_svg/jovial_svg.dart';

import '../support/svg_test_server.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  ImageCache createImageCache() => ManagedImageCache();
}

const _url = 'https://cdn.example.org/avatar.png';
const _bucket = BlobImageCache.avatarBucket;

Uint8List _svg({bool large = false, String color = 'blue'}) => utf8.encode(
  '<svg xmlns="http://www.w3.org/2000/svg" width="300" height="100" viewBox="50 40 300 100">'
  '${large ? '<!--${'a' * (80 << 10)}-->' : ''}'
  '<rect x="50" y="40" width="300" height="100" fill="red"/>'
  '<rect x="150" y="40" width="100" height="100" fill="$color">'
  '<animate attributeName="opacity" from="1" to="0" dur="1s" repeatCount="indefinite"/>'
  '</rect></svg>',
);

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 300; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  fail('SVG 未在测试时限内完成');
}

void main() {
  _Binding();
  late Directory root;
  late SvgTestServer server;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('fluxdo-static-svg-');
    server = SvgTestServer()
      ..bytes = _svg()
      ..headers = {
        'cache-control': ['public, max-age=600'],
      };
    await server.install(root);
  });
  tearDown(() async {
    SvgResvgService.debugReset();
    await server.uninstall();
    await root.delete(recursive: true);
  });

  const avatar = AppWindow(
    home: Center(child: SmartAvatar(imageUrl: _url, radius: 20)),
  );
  final vector = find.byWidgetPredicate((w) => w is ScalableImageWidget);
  final raster = find.byWidgetPredicate(
    (w) => w is RawImage && w.image != null,
  );

  testWidgets('伪装为 PNG 的大型 SVG 头像直接复用响应，重挂同步出图，不创建播放器', (tester) async {
    server.bytes = _svg(large: true);
    await tester.pumpWidget(avatar);
    await _until(tester, () => raster.evaluate().isNotEmpty);
    expect(find.byType(AnimatedSvgView), findsNothing);
    expect(find.byType(StaticSvgView), findsOneWidget);
    expect(tester.widget<RawImage>(raster).fit, BoxFit.cover);
    expect(tester.getSize(raster), const Size.square(40));
    final cached = StaticSvgCache.peek(_bucket, _url);
    expect(cached?.useResvg, isTrue);
    expect(cached?.animated, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(avatar);
    expect(raster, findsOneWidget);
    expect(StaticSvgCache.peek(_bucket, _url), same(cached));
    expect(server.requests, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    // 异步落盘在 widget 测试的虚拟时钟内发起，等策略写完再结束该时钟。
    await _until(
      tester,
      () => root
          .listSync(recursive: true)
          .any((file) => file.path.endsWith('.http.json')),
    );
    AuthSession().advance();
    expect(StaticSvgCache.peek(_bucket, _url), isNull);
    // 元数据文件在 rename 返回前就可能可见。虚拟时钟结束前等写入队列真正清空。
    var flushed = false;
    unawaited(BlobImageCache.configureForTesting().then((_) => flushed = true));
    await _until(tester, () => flushed);
  });

  testWidgets('分享时等待无扩展名提示的 SVG 头像完成嗅探、解析和首绘', (tester) async {
    server.headers = {
      'cache-control': ['no-store'],
    };
    server.gate = Completer<void>();
    final controller = ImageCaptureController();
    await tester.pumpWidget(
      ImageCaptureScope(controller: controller, child: avatar),
    );
    bool? ready;
    controller.waitForPaint().then((value) => ready = value);
    await _until(tester, () => server.requests.isNotEmpty);
    await tester.pump();
    expect(ready, isNull);
    server.gate!.complete();
    await _until(tester, () => ready != null);
    expect(ready, isTrue);
    expect(vector, findsOneWidget);
    expect(server.requests, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('no-store 头像每次挂载恰好一次请求，小图走矢量路径', (tester) async {
    server.headers = {
      'cache-control': ['no-store'],
    };
    for (var i = 1; i <= 2; i++) {
      await tester.pumpWidget(avatar);
      await _until(tester, () => vector.evaluate().isNotEmpty);
      expect(server.requests, hasLength(i));
      expect(StaticSvgCache.peek(_bucket, _url), isNull);
      expect(find.byType(AnimatedSvgView), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('无 SVG 后缀的徽章按内容识别，沿用 contain 和原有边长', (tester) async {
    server.headers = {
      'cache-control': ['no-store'],
    };
    await tester.pumpWidget(
      const AppWindow(
        home: Center(child: FlairBadge(flairUrl: _url, size: 24)),
      ),
    );
    await _until(tester, () => vector.evaluate().isNotEmpty);
    expect(tester.getSize(vector), const Size.square(24));
    expect(
      tester.widget<StaticSvgImage>(find.byType(StaticSvgImage)).fit,
      BoxFit.contain,
    );
    expect(server.requests, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  test('公开 SVG 只复用已校验的同一份响应，替换、撤销和 Cookie 变化立即失效', () async {
    Future<PreparedSvg> load({bool refresh = false}) async {
      final bytes = await BlobImageCache.fetch(
        _bucket,
        _url,
        revalidate: refresh,
      );
      return StaticSvgCache.load(bytes, bucket: _bucket, url: _url);
    }

    final first = await load();
    expect(StaticSvgCache.peek(_bucket, _url), same(first));
    expect(StaticSvgCache.peek(BlobImageCache.contentBucket, _url), isNull);
    expect(
      BlobImageCache.reusableSvgPolicy(_bucket, _url, bytes: _svg()),
      isNull,
    );
    server.bytes = _svg(color: 'green');
    final second = await load(refresh: true);
    expect(second.source, contains('green'));
    expect(StaticSvgCache.peek(_bucket, _url), same(second));
    SvgImageCookies.invalidate();
    expect(StaticSvgCache.peek(_bucket, _url), isNull);
    await load();
    expect(StaticSvgCache.peek(_bucket, _url), isNotNull);
    SvgImageCookies.revokeSharedUrl(_url);
    expect(StaticSvgCache.peek(_bucket, _url), isNull);
  });

  test('自绘卡片居中裁切，无缓存许可的图像不会交给后挂载的卡片', () async {
    server.bytes = _svg(large: true);
    server.headers = {
      'cache-control': ['no-store'],
    };
    for (var n = 1; n <= 2; n++) {
      final requester = RenderConstrainedBox(
        additionalConstraints: const BoxConstraints(),
      );
      try {
        ui.Image? image;
        for (var i = 0; i < 300; i++) {
          image = TopicCardImages.lookup(_url, requester);
          if (image != null) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(server.requests, hasLength(n));
        expect(image?.width, 96);
        expect(image?.height, 96);
        final data = (await image!.toByteData())!;
        expect(data.getUint32((48 * 96 + 6) * 4), 0x0000ffff);
      } finally {
        TopicCardImages.releaseRequester(requester);
        requester.dispose();
      }
    }
  });

  test('过期或强制重验的响应不允许从静态缓存直接取图', () async {
    for (final control in ['public, max-age=0', 'no-cache, max-age=600']) {
      server.headers = {
        'cache-control': [control],
      };
      final bytes = await BlobImageCache.fetch(_bucket, _url);
      await StaticSvgCache.load(bytes, bucket: _bucket, url: _url);
      expect(StaticSvgCache.peek(_bucket, _url), isNull);
    }
    expect(server.requests, hasLength(2));
  });

  testWidgets('大型内联 SVG 按根标签预留高度，换图后不提交旧结果', (tester) async {
    Widget screen(String source) => AppWindow(
      home: Center(
        child: SizedBox(width: 240, child: InlineSvgView(svgSource: source)),
      ),
    );
    final source = utf8
        .decode(_svg(large: true))
        .replaceAll(RegExp(r'<animate[^>]*>'), '');
    await tester.pumpWidget(screen(source));
    final inline = find.byType(InlineSvgView);
    expect(tester.getSize(inline), const Size(240, 80));
    await _until(tester, () => raster.evaluate().isNotEmpty);
    expect(tester.getSize(inline), const Size(240, 80));
    await tester.pumpWidget(screen(source.replaceFirst('blue', 'green')));
    await tester.pumpWidget(
      screen('<svg width="100" height="50"><rect width="1" height="1"/></svg>'),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(inline), const Size(240, 120));
    expect(vector, findsOneWidget);
    expect(raster, findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test('复杂 SVG 导出按自然尺寸分配，超过原生上限仍保留分辨率', () async {
    for (final width in [96, 5000]) {
      final source =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $width 64">'
          '<!--${'x' * (32 << 10)}--><rect width="$width" height="64" fill="red"/></svg>';
      final png = await ImageToolBytes.png(utf8.encode(source));
      final codec = await ui.instantiateImageCodec(png);
      addTearDown(codec.dispose);
      final frame = await codec.getNextFrame();
      addTearDown(frame.image.dispose);
      expect(frame.image.width, width);
      expect(frame.image.height, 64);
      if (width == 96) {
        final hit = SvgResvgService.peek(source, maxWidth: 96, maxHeight: 64);
        expect(hit, isNotNull);
        hit!.image.dispose();
      }
    }
  });

  test('同源动画仅在正文和内联启用，后台不可用时静态分支仍能绘制', () async {
    final bytes = _svg(large: true);
    for (final usage in [SvgUsage.content, SvgUsage.inline]) {
      final doc = await PreparedSvg.fromBytes(bytes, usage: usage, dark: true);
      expect(doc.animated, isTrue);
      expect(doc.useResvg, isFalse);
    }
    SvgResvgService.debugForceFallback = true;
    final doc = await PreparedSvg.fromBytes(bytes);
    expect(doc.animated, isFalse);
    expect(doc.useResvg, isFalse);
    expect(doc.source, isNot(contains('<animate')));
    final image = await doc.rasterize(
      outputSize: (_) => const Size.square(96),
      fit: BoxFit.cover,
    );
    addTearDown(image.dispose);
    expect(
      (await image.toByteData())!.getUint32((48 * 96 + 6) * 4),
      0x0000ffff,
    );
  });
}
