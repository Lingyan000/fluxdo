import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart'
    show discourseImageProvider, resizeContentImage;
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/image_region_decoder.dart';

class _Images implements HttpClientAdapter {
  int requests = 0;
  int cancelled = 0;
  List<int> bytes = [1, 2, 3];
  final responseGates = <String, Completer<void>>{};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    final gate = responseGates[options.path];
    if (gate != null) {
      await Future.any([
        gate.future,
        if (cancelFuture != null)
          cancelFuture.then((_) {
            cancelled++;
            throw DioException(
              requestOptions: options,
              type: DioExceptionType.cancel,
            );
          }),
      ]);
    }
    return ResponseBody.fromBytes(bytes, 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const bucket = BlobImageCache.contentBucket;
  const url = 'https://cdn.example.com/a.png';
  late Directory root;
  late _Images adapter;
  late DioHttpClient client;
  final gates = <Completer<void>>[];

  Future<void> configure(Future<void> Function()? beforeWrite) =>
      BlobImageCache.configureForTesting(
        root: root,
        client: client,
        beforeWrite: beforeWrite,
      );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('blob-image-pipeline-');
    adapter = _Images();
    final dio = Dio()..httpClientAdapter = adapter;
    client = DioHttpClient.withClients(dio, dio);
    await configure(null);
  });

  tearDown(() async {
    for (final gate in gates) {
      if (!gate.isCompleted) gate.complete();
    }
    gates.clear();
    await BlobImageCache.configureForTesting();
    await root.delete(recursive: true);
  });

  Future<List<(int, int)>> frameSizes(ImageProvider image, int count) async {
    final frames = <(int, int)>[];
    final loaded = Completer<void>();
    final stream = image.resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) {
      frames.add((info.image.width, info.image.height));
      info.dispose();
      if (frames.length == count) loaded.complete();
    }, onError: loaded.completeError);
    stream.addListener(listener);
    try {
      await loaded.future.timeout(const Duration(seconds: 5));
      return frames;
    } finally {
      stream.removeListener(listener);
      await image.evict();
    }
  }

  const png =
      'iVBORw0KGgoAAAANSUhEUgAAAAUAAAAFCAYAAACNbyblAAAAHElEQVQI12P4//8/'
      'w38GIAXDIBKE0DHxgljNBAAO9TXL0Y4OHwAAAABJRU5ErkJggg==';
  const inline = 'data:image/png;base64,$png';

  test('普通图、动图和 AVIF 的诊断标签省略内嵌数据，缓存键仍区分图片', () {
    for (final mime in ['png', 'gif', 'webp', 'apng', 'avif']) {
      final uri = 'data:image/$mime;base64,$png';
      final provider = discourseImageProvider(uri);
      expect(provider.toString(), isNot(contains(png)));
      expect(
        resizeContentImage(provider, width: 80, height: 60).toString(),
        isNot(contains(png)),
      );
      expect(provider, equals(discourseImageProvider(uri)));
      expect(provider, isNot(equals(discourseImageProvider('${uri}AA'))));
    }
  });

  test('内嵌 PNG 在正文、查看器和高清区域直接读取，仅导出文件时写盘', () async {
    final image = discourseImageProvider(inline);
    final original = discourseImageProvider(
      inline,
      bucket: BlobImageCache.originalBucket,
    );
    expect(image.toString(), isNot(contains(png)));
    expect(
      await frameSizes(resizeContentImage(image, width: 3, height: 3), 1),
      [(3, 3)],
    );
    expect(await frameSizes(original, 1), [(5, 5)]);
    expect(
      await BlobImageCache.read(BlobImageCache.originalBucket, inline),
      base64Decode(png),
    );
    await BlobImageCache.precache(bucket, inline);
    expect(root.listSync(), isEmpty);
    final files = await Future.wait([
      BlobImageCache.getFile(bucket, inline),
      BlobImageCache.getFile(bucket, 'data:image/png;base64,\n$png'),
    ]);
    final file = files.first;
    expect(files.last.path, file.path);
    expect((await BlobImageCache.getFile(bucket, inline)).path, file.path);
    expect(root.listSync(recursive: true).whereType<File>(), hasLength(1));
    expect(file.path, endsWith('.png'));
    expect(await file.readAsBytes(), base64Decode(png));
    expect(adapter.requests, 0);
  });

  test('内嵌图兼容参数、换行和转义，SVG 按声明分流并校验内容', () async {
    final wrapped =
        ' \tDATA:IMAGE/PNG;charset=utf-8;BASE64,\r\n${Uri.encodeComponent(png)}';
    expect(await BlobImageCache.fetch(bucket, wrapped), base64Decode(png));
    // 让编码文本超过后台解码阈值，验证跨 isolate 返回的字节完整。
    final svg = utf8.encode(
      '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10">'
      '<desc>${'x' * (64 << 10)}</desc></svg>',
    );
    final uri = 'data:image/svg+xml;base64,${base64Encode(svg)}';
    expect(BlobImageCache.isKnownSvgUrl(uri), isTrue);
    expect(BlobImageCache.httpUrlExtension(uri), 'svg');
    expect(await BlobImageCache.fetch(bucket, uri), svg);
    expect(adapter.requests, 0);
  });

  test('非图片、伪造类型、损坏和已取消的内嵌图片均不访问网络', () async {
    for (final bad in [
      'data:text/html;base64,$png',
      'data:image/png,$png',
      'data:image/jpeg;base64,$png',
      'data:image/png;base64,',
      'data:image/png;base64,!!',
      'data:image/png;base64,SGVsbG8=',
    ]) {
      await expectLater(
        BlobImageCache.fetch(bucket, bad),
        throwsFormatException,
      );
      expect(await BlobImageCache.read(bucket, bad), isNull);
      await expectLater(
        BlobImageCache.getFile(bucket, bad),
        throwsFormatException,
      );
    }
    final token = CancelToken()..cancel();
    await expectLater(
      BlobImageCache.fetch(bucket, inline, cancellation: token),
      throwsA(same(token.cancelError)),
    );
    expect(root.listSync(), isEmpty);
    expect(adapter.requests, 0);
  });

  test('静态 WebP 按正文物理尺寸等比缩小，原图限幅和缓存键独立', () async {
    // 1380×1380 的纯色无损 WebP。
    adapter.bytes = base64Decode(
      'UklGRnQAAABXRUJQVlA4TGgAAAAvY8VYAQdQv/rVr/8BAUnS//2BEf3P+M9//vOf//znP//5'
      'z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//'
      '+c9//vOf//znP//5z/+ZAQ==',
    );
    const url = 'https://cdn.example.com/static.webp';
    final original = discourseImageProvider(url);
    ImageProvider sized(int width, int height) =>
        resizeContentImage(original, width: width, height: height);
    expect(sized(549, 4096), equals(sized(549, 4096)));
    expect(sized(549, 4096), isNot(sized(300, 4096)));
    expect(sized(549, 4096), isNot(original));
    expect(await frameSizes(sized(549, 4096), 1), [(549, 549)]);
    expect(await frameSizes(sized(900, 300), 1), [(300, 300)]);
    expect(await frameSizes(original, 1), [(1280, 1280)]);
    final viewer = discourseImageProvider(url, staticMaxDimension: 2400);
    expect(viewer, isNot(original));
    expect(
      viewer,
      isNot(discourseImageProvider(url, staticMaxDimension: 2048)),
    );
    expect(await frameSizes(viewer, 1), [(1380, 1380)]);
    expect(adapter.requests, 1);
  });

  testWidgets('同扩展名的多帧 WebP 仍按动图尺寸连续播放', (tester) async {
    // 动图只在宿主可出帧时继续播放，先挂载根节点。
    await tester.pumpWidget(const SizedBox.shrink());
    // 两帧 1100×1000 动图，触发流式播放分支，无需测试机加载原生库。
    adapter.bytes = base64Decode(
      'UklGRuwAAABXRUJQVlA4WAoAAAACAAAASwQA5wMAQU5JTQYAAAD/////AABBTk1GXAAAAAAA'
      'AAAAAEsEAOcDAFAAAAJWUDhMQwAAAC9LxPkABxD9j/4HBCRJ//+TEf3P+M9//vOf//znP//5'
      'z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5/8sAQU5NRlwAAAAAAAAAAABLBADn'
      'AwBQAAAAVlA4TEMAAAAvS8T5AAcQ0f/+BwQkSf//kxH9z/jPf/7zn//85z//+c9//vOf//zn'
      'P//5z3/+85///Oc///nPf/7zn//85z//+f/LAA==',
    );
    final image = resizeContentImage(
      discourseImageProvider('https://cdn.example.com/animated.webp'),
      width: 120,
      height: 120,
    );
    final viewer = discourseImageProvider(
      'https://cdn.example.com/animated.webp',
      staticMaxDimension: 600,
    );
    final embedded = resizeContentImage(
      discourseImageProvider(
        'data:image/webp;base64,${base64Encode(adapter.bytes)}',
      ),
      width: 120,
      height: 120,
    );
    await tester.runAsync(() async {
      for (final provider in [image, viewer, embedded]) {
        expect(await frameSizes(provider, 2), [(1100, 1000), (1100, 1000)]);
      }
      final bytes = Uint8List.fromList(adapter.bytes);
      expect(await imageRegionSourceSize(bytes), isNull);
    });
    expect(adapter.requests, 1);
  });

  test('查看器等候转场期间仍下载原图，同一缓存键的消费者在放行后共用首帧', () async {
    adapter.bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=',
    );
    final downloaded = Completer<void>();
    await configure(() async => downloaded.complete());
    final opening = Completer<void>();
    gates.add(opening);
    final source = BlobImageProvider(
      url,
      bucket: BlobImageCache.originalBucket,
      priority: DownloadPriority.high,
      decodeAfter: opening.future,
    );
    const other = BlobImageProvider(url, bucket: BlobImageCache.originalBucket);
    final stream = source.resolve(ImageConfiguration.empty);
    final loaded = Completer<void>();
    final listener = ImageStreamListener((info, _) {
      info.dispose();
      loaded.complete();
    }, onError: loaded.completeError);
    stream.addListener(listener);
    addTearDown(() {
      stream.removeListener(listener);
      PaintingBinding.instance.imageCache.evict(source);
    });

    await downloaded.future.timeout(const Duration(seconds: 5));
    expect(other.resolve(ImageConfiguration.empty).key, same(stream.key));
    expect(await BlobImageCache.read(source.bucket, url), adapter.bytes);
    expect(loaded.isCompleted, isFalse);
    opening.complete();
    await loaded.future.timeout(const Duration(seconds: 5));
    expect(adapter.requests, 1);
  });

  test('一个消费者取消不影响另一个，最后一个退出才取消传输', () async {
    final gate = Completer<void>();
    gates.add(gate);
    adapter.responseGates[url] = gate;
    final a = CancelToken();
    final b = CancelToken();
    final first = BlobImageCache.fetch(bucket, url, cancellation: a);
    final second = BlobImageCache.fetch(bucket, url, cancellation: b);
    final firstError = expectLater(first, throwsA(isA<DioException>()));
    final secondError = expectLater(second, throwsA(isA<DioException>()));
    while (adapter.requests == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
    a.cancel();
    await firstError;
    expect(adapter.requests, 1);
    expect(adapter.cancelled, 0);
    b.cancel();
    await secondError;
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(adapter.cancelled, 1);
  });

  test('显示消费者退出不取消并行保存，完成后文件仍可用', () async {
    final gate = Completer<void>();
    gates.add(gate);
    adapter.responseGates[url] = gate;
    final cancel = CancelToken();
    final viewing = BlobImageCache.fetch(bucket, url, cancellation: cancel);
    final failed = expectLater(viewing, throwsA(isA<DioException>()));
    final saving = BlobImageCache.getFile(bucket, url);
    while (adapter.requests == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
    cancel.cancel();
    await failed;
    gate.complete();
    expect(await (await saving).readAsBytes(), [1, 2, 3]);
    expect(adapter.requests, 1);
    expect(adapter.cancelled, 0);
  });

  test('字节先返回、重复读不重下，getFile 必须等原子落盘完成', () async {
    final gate = Completer<void>();
    gates.add(gate);
    await configure(() => gate.future);
    final first = await BlobImageCache.fetch(bucket, url);
    expect(first, [1, 2, 3]);
    expect(await BlobImageCache.contains(bucket, url), isFalse);
    final again = await BlobImageCache.fetch(bucket, url);
    expect(identical(first, again), isTrue);
    expect(await BlobImageCache.read(bucket, url), first);
    var fileReady = false;
    final file = BlobImageCache.getFile(bucket, url).then((f) {
      fileReady = true;
      return f;
    });
    await Future<void>.delayed(Duration.zero);
    expect(fileReady, isFalse);
    expect(adapter.requests, 1);
    gate.complete();
    expect(await (await file).readAsBytes(), [1, 2, 3]);
  });

  test('写入失败不影响已下载图片，但文件消费者收到明确错误', () async {
    final gate = Completer<void>();
    gates.add(gate);
    await configure(() async {
      await gate.future;
      throw FileSystemException('disk full');
    });
    expect(await BlobImageCache.fetch(bucket, url), [1, 2, 3]);
    final file = BlobImageCache.getFile(bucket, url);
    final error = expectLater(file, throwsA(isA<FileSystemException>()));
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    await error;
  });

  test('清缓存等待已有写入收尾，不会在清理后复活旧文件', () async {
    final gate = Completer<void>();
    gates.add(gate);
    await configure(() => gate.future);
    await BlobImageCache.fetch(bucket, url);
    final clearing = BlobImageCache.clearBucket(bucket);
    gate.complete();
    await clearing;
    expect(await BlobImageCache.read(bucket, url), isNull);
    expect(await BlobImageCache.contains(bucket, url), isFalse);
  });

  test('清理前发起、清理后完成的下载只返回字节，不写回缓存', () async {
    final gate = Completer<void>();
    gates.add(gate);
    adapter.responseGates[url] = gate;
    final download = BlobImageCache.fetch(bucket, url);
    while (adapter.requests == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await BlobImageCache.clearAll();
    gate.complete();
    expect(await download, [1, 2, 3]);
    expect(await BlobImageCache.contains(bucket, url), isFalse);
  });

  test('写盘背压期间继续占下载槽，前台仍可用保留槽', () async {
    final gate = Completer<void>();
    gates.add(gate);
    await configure(() => gate.future);
    // 两个后台写入占满预算；后面五个普通下载完成后阻塞于写入准入。
    await BlobImageCache.fetch(bucket, '$url?i=0');
    await BlobImageCache.fetch(bucket, '$url?i=1');
    final pending = [
      for (var i = 2; i < 10; i++) BlobImageCache.fetch(bucket, '$url?i=$i'),
    ];
    while (adapter.requests < 7) {
      await Future<void>.delayed(Duration.zero);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(adapter.requests, 7);
    final visible = BlobImageCache.fetch(
      bucket,
      '$url?visible',
      priority: DownloadPriority.high,
    );
    while (adapter.requests < 8) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(adapter.requests, 8);
    gate.complete();
    await Future.wait([...pending, visible]);
    expect(adapter.requests, 11);
  });
}
