import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/live_photo/live_photo_cache.dart';

final _mp4 = Uint8List.fromList([
  0,
  0,
  0,
  24,
  0x66,
  0x74,
  0x79,
  0x70,
  0x69,
  0x73,
  0x6f,
  0x6d,
  ...List.filled(80, 0),
]);

class _Clips implements HttpClientAdapter {
  final requests = <String>[];
  final ranges = <String?>[];
  final validators = <String?>[];
  Uint8List bytes = _mp4;
  int status = 200;
  bool declaredSize = true;
  Completer<void>? hold;
  int cancelled = 0;
  bool supportsRange = false;
  String etag = '"original"';
  bool invalidRange = false;
  bool truncated = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.path);
    final range = options.headers['Range'] as String?;
    ranges.add(range);
    validators.add(options.headers['If-Range'] as String?);
    if (hold != null) {
      await Future.any([
        hold!.future,
        cancelFuture!.then((_) {
          cancelled++;
          throw DioException.requestCancelled(
            requestOptions: options,
            reason: '取消',
          );
        }),
      ]);
    }
    var responseBytes = bytes;
    var responseStatus = status;
    String? contentRange;
    if (supportsRange && status == 200 && range != null) {
      final bounds = range.substring(6).split('-').map(int.parse).toList();
      final start = bounds[0];
      final end = min(bounds[1], bytes.length - 1);
      responseBytes = Uint8List.sublistView(bytes, start, end + 1);
      responseStatus = 206;
      contentRange =
          'bytes ${invalidRange ? start + 1 : start}-$end/${bytes.length}';
    }
    return ResponseBody.fromBytes(
      truncated
          ? responseBytes.sublist(0, responseBytes.length - 1)
          : responseBytes,
      responseStatus,
      headers: {
        if (declaredSize) 'content-length': ['${responseBytes.length}'],
        if (contentRange != null) 'content-range': [contentRange],
        'etag': [etag],
        'content-type': ['application/x-xz'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Clips adapter;
  late DioHttpClient client;
  late LivePhotoCache cache;
  final tokens = <CancelToken>[];
  CancelToken consumer() {
    final token = CancelToken();
    tokens.add(token);
    return token;
  }

  const url = 'https://example.test/short/live.xz';
  late HttpOverrides? originalHttpOverrides;

  setUp(() async {
    originalHttpOverrides = HttpOverrides.current;
    // 只让测试访问缓存自身的回环端点，上游始终由 _Clips 模拟。
    HttpOverrides.global = _LocalHttpOverrides();
    root = await Directory.systemTemp.createTemp('live-photo-cache-');
    adapter = _Clips();
    final dio = Dio()..httpClientAdapter = adapter;
    client = DioHttpClient.withClients(dio, dio);
    cache = LivePhotoCache(directory: () async => root, client: client);
  });
  tearDown(() async {
    for (final token in tokens) {
      token.cancel();
    }
    tokens.clear();
    await cache.clear();
    HttpOverrides.global = originalHttpOverrides;
  });

  test('首次只下载一次，按真实格式缓存；新实例无需请求网络', () async {
    final first = await cache.load(url, cancellation: consumer());
    expect(first.path, endsWith('.mp4'));
    expect(await first.readAsBytes(), _mp4);
    final restarted = LivePhotoCache(
      directory: () async => root,
      client: client,
    );
    final again = await restarted.load(url, cancellation: consumer());
    expect(again.absolute.uri, first.absolute.uri);
    expect(adapter.requests, [url]);
  });

  test('预取与点击共享下载，一个退出不取消另一个', () async {
    adapter.hold = Completer<void>();
    final first = consumer();
    final background = cache.load(url, cancellation: first, prefetch: true);
    final cancelled = expectLater(background, throwsA(isA<DioException>()));
    final foreground = cache.load(url, cancellation: consumer());
    await Future<void>.delayed(const Duration(milliseconds: 30));
    first.cancel();
    await cancelled;
    adapter.hold!.complete();
    expect(await (await foreground).exists(), isTrue);
    expect(adapter.requests, [url]);
    expect(adapter.cancelled, 0);
  });

  test('最后一个使用者退出取消请求，重试重新下载', () async {
    adapter.hold = Completer<void>();
    final token = consumer();
    final pending = cache.load(url, cancellation: token);
    final cancelled = expectLater(pending, throwsA(isA<DioException>()));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    token.cancel();
    await cancelled;
    adapter.hold = null;
    expect(
      await (await cache.load(url, cancellation: consumer())).exists(),
      isTrue,
    );
    expect(adapter.cancelled, 1);
    expect(adapter.requests, hasLength(2));
  });

  test('失败响应不落盘，重试可恢复', () async {
    adapter.status = 503;
    await expectLater(
      cache.load(url, cancellation: consumer()),
      throwsA(isA<HttpStatusException>()),
    );
    adapter.status = 200;
    final file = await cache.load(url, cancellation: consumer());
    expect(await file.readAsBytes(), _mp4);
    expect(adapter.requests, hasLength(2));
  });

  test('错误内容和无 Content-Length 的超大响应不缓存', () async {
    adapter.bytes = Uint8List.fromList('<html>login</html>'.codeUnits);
    await expectLater(
      cache.load(url, cancellation: consumer()),
      throwsFormatException,
    );
    adapter.bytes = _mp4;
    adapter.declaredSize = false;
    final small = LivePhotoCache(
      directory: () async => root,
      client: client,
      maxClipBytes: 32,
    );
    await expectLater(
      small.load(url, cancellation: consumer()),
      throwsStateError,
    );
    expect(await root.list(recursive: true).toList(), isEmpty);
  });

  test('系统删除缓存后重新下载，清理时不会留下在途写入', () async {
    final file = await cache.load(url, cancellation: consumer());
    await file.delete();
    await cache.load(url, cancellation: consumer());
    expect(adapter.requests, hasLength(2));
    adapter.hold = Completer<void>();
    final pending = cache.load('$url?next=1', cancellation: consumer());
    final cancelled = expectLater(pending, throwsA(isA<DioException>()));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await cache.clear();
    await cancelled;
    expect(await root.exists(), isFalse);
  });

  test('容量超限淘汰旧副本，过期副本会重新下载', () async {
    final small = LivePhotoCache(
      directory: () async => root,
      client: client,
      maxBytes: _mp4.length,
    );
    final token = consumer();
    final old = await small.load(url, cancellation: token);
    token.cancel();
    await Future<void>.delayed(Duration.zero);
    await old.setLastModified(DateTime.now().subtract(const Duration(days: 1)));
    final recent = await small.load('$url?next=1', cancellation: consumer());
    await small.trim();
    expect(await old.exists(), isFalse);
    expect(await recent.exists(), isTrue);
    await recent.setLastModified(
      DateTime.now().subtract(const Duration(days: 8)),
    );
    await small.load('$url?next=1', cancellation: consumer());
    expect(adapter.requests, hasLength(3));
    await small.clear();
  });

  void progressiveClip() {
    adapter.supportsRange = true;
    adapter.bytes = Uint8List.fromList([
      ..._mp4,
      ...List.generate(900000, (i) => i % 251),
    ]);
  }

  Future<({int status, HttpHeaders headers, List<int> bytes})> read(
    Uri uri, {
    String? range,
    String method = 'GET',
  }) async {
    final http = HttpClient();
    try {
      final request = await http.openUrl(method, uri);
      if (range != null) request.headers.set('Range', range);
      final response = await request.close();
      final bytes = await response.fold<List<int>>(
        [],
        (all, chunk) => all..addAll(chunk),
      );
      return (
        status: response.statusCode,
        headers: response.headers,
        bytes: bytes,
      );
    } finally {
      http.close(force: true);
    }
  }

  test('冷启动只读首段即可提供播放地址，Range 和 HEAD 不重新下载首段', () async {
    progressiveClip();
    final resource = await cache.open(
      url,
      cancellation: consumer(),
      prefetch: true,
    );
    expect(resource.isFile, isFalse);
    expect(resource.uri.host, '127.0.0.1');
    expect(resource.uri.path, endsWith('.mp4'));
    expect(adapter.ranges, ['bytes=0-65535']);
    final head = await read(resource.uri, method: 'HEAD');
    expect(head.status, 200);
    expect(head.headers.contentLength, adapter.bytes.length);
    expect(head.headers.contentType!.mimeType, 'video/mp4');
    expect(head.bytes, isEmpty);
    final beginning = await read(resource.uri, range: 'bytes=0-15');
    expect(beginning.status, 206);
    expect(beginning.bytes, adapter.bytes.sublist(0, 16));
    expect(
      beginning.headers.value('content-range'),
      'bytes 0-15/${adapter.bytes.length}',
    );
    expect(adapter.requests, hasLength(1));
    final tail = await read(resource.uri, range: 'bytes=-32');
    expect(tail.bytes, adapter.bytes.sublist(adapter.bytes.length - 32));
    expect(adapter.requests, hasLength(2), reason: '尾部容器信息可以直接读取，无需下载中间数据');
    expect(adapter.validators.last, adapter.etag);
  });

  test('播放和完整缓存共用分段，并发重复 Range 只请求一次', () async {
    progressiveClip();
    final resource = await cache.open(url, cancellation: consumer());
    final responses = await Future.wait([
      read(resource.uri, range: 'bytes=65536-65599'),
      read(resource.uri, range: 'bytes=65536-65599'),
    ]);
    expect(responses.every((r) => r.status == 206), isTrue);
    expect(responses.first.bytes, adapter.bytes.sublist(65536, 65600));
    expect(adapter.requests, hasLength(2));
    final full = await read(resource.uri);
    expect(full.bytes, adapter.bytes);
    final file = await cache.load(url, cancellation: consumer());
    expect(await file.readAsBytes(), adapter.bytes);
    expect(adapter.ranges.toSet().length, adapter.ranges.length);
    final restarted = LivePhotoCache(
      directory: () async => root,
      client: client,
    );
    final fromDisk = await restarted.open(url, cancellation: consumer());
    expect(fromDisk.isFile, isTrue);
    expect(adapter.requests, hasLength(5));
    await restarted.clear();
  });

  test('后续分段尚未完成时，播放器已经收到首段', () async {
    progressiveClip();
    final resource = await cache.open(url, cancellation: consumer());
    adapter.hold = Completer<void>();
    final http = HttpClient();
    final response = await (await http.getUrl(resource.uri)).close();
    final first = Completer<List<int>>();
    final subscription = response.listen((bytes) {
      if (!first.isCompleted) first.complete(bytes);
    });
    final bytes = await first.future.timeout(const Duration(seconds: 3));
    expect(bytes, isNotEmpty);
    expect(bytes, adapter.bytes.sublist(0, bytes.length));
    expect(adapter.hold!.isCompleted, isFalse);
    adapter.hold!.complete();
    await subscription.cancel();
    http.close(force: true);
  });

  test('分段读取中清理缓存会取消上游，完成后不留下文件或监听端点', () async {
    progressiveClip();
    final token = consumer();
    final resource = await cache.open(url, cancellation: token);
    adapter.hold = Completer<void>();
    final cancelled = expectLater(
      read(resource.uri, range: 'bytes=65536-65599'),
      throwsA(isA<Exception>()),
    );
    while (adapter.requests.length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await cache.clear();
    await cancelled;
    expect(token.isCancelled, isTrue);
    expect(adapter.cancelled, 1);
    expect(await root.exists(), isFalse);
  });

  test('短片跨两个使用者保留同一地址，最后退出才回收未完成分段', () async {
    progressiveClip();
    final first = consumer();
    final second = consumer();
    final background = await cache.open(
      url,
      cancellation: first,
      prefetch: true,
    );
    final foreground = await cache.open(url, cancellation: second);
    expect(background.uri, foreground.uri);
    first.cancel();
    final response = await read(foreground.uri, range: 'bytes=65536-65599');
    expect(response.bytes, adapter.bytes.sublist(65536, 65600));
    second.cancel();
    await Future<void>.delayed(Duration.zero);
    // 再次获取会等待旧会话关闭，重新准备未完整下载的短片。
    final next = await cache.open(url, cancellation: consumer());
    expect(next.uri, isNot(foreground.uri));
    expect(
      adapter.ranges.where((range) => range == 'bytes=0-65535'),
      hasLength(2),
    );
    expect(
      await root
          .list(recursive: true)
          .where((file) => file.path.endsWith('chunk-1.part'))
          .toList(),
      isEmpty,
    );
  });

  test('临时分段网络失败后允许重取，成功分段不重复下载', () async {
    progressiveClip();
    final resource = await cache.open(url, cancellation: consumer());
    adapter.status = 503;
    await expectLater(
      read(resource.uri, range: 'bytes=65536-65599'),
      throwsA(isA<Exception>()),
    );
    adapter.status = 200;
    final retried = await read(resource.uri, range: 'bytes=65536-65599');
    expect(retried.bytes, adapter.bytes.sublist(65536, 65600));
    expect(
      adapter.ranges.where((range) => range == 'bytes=0-65535'),
      hasLength(1),
    );
  });

  test('非法范围与未知地址不能读取短片，关闭后撤销回环端点', () async {
    progressiveClip();
    final token = consumer();
    final resource = await cache.open(url, cancellation: token);
    for (final range in [
      'bytes=9999999-',
      'bytes=5-1',
      'bytes=-0',
      'bytes=0-1,4-5',
    ]) {
      final response = await read(resource.uri, range: range);
      expect(response.status, 416);
      expect(
        response.headers.value('content-range'),
        'bytes */${adapter.bytes.length}',
      );
    }
    expect((await read(resource.uri.replace(path: '/other.mp4'))).status, 404);
    expect((await read(resource.uri, method: 'POST')).status, 405);
    expect(adapter.requests, hasLength(1));
    await cache.clear();
    expect(token.isCancelled, isTrue);
    await expectLater(read(resource.uri), throwsA(isA<SocketException>()));
  });

  test('错误范围、截断响应和中途变化不能拼成有效缓存', () async {
    progressiveClip();
    adapter.invalidRange = true;
    await expectLater(
      cache.open(url, cancellation: consumer()),
      throwsFormatException,
    );
    adapter.invalidRange = false;
    adapter.truncated = true;
    await expectLater(
      cache.open(url, cancellation: consumer()),
      throwsFormatException,
    );
    adapter.truncated = false;
    await cache.open(url, cancellation: consumer());
    adapter.etag = '"changed"';
    await expectLater(
      cache.load(url, cancellation: consumer()),
      throwsFormatException,
    );
    expect(
      await root
          .list(recursive: true)
          .where((f) => f.path.endsWith('.mp4'))
          .toList(),
      isEmpty,
    );
  });
}

class _LocalHttpOverrides extends HttpOverrides {}
