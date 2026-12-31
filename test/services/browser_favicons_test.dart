import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/browser_favicons.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import '../support/browser_test_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late BrowserTestController controller;
  late BrowserFavicons icons;

  const url = 'https://news.example/path?query=private#title';

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('browser_icons_');
    await BlobImageCache.configureForTesting(root: directory);
    controller = BrowserTestController();
    icons = BrowserFavicons();
  });

  tearDown(() async {
    await BlobImageCache.configureForTesting();
    await directory.delete(recursive: true);
  });

  Future<Uint8List> png(int size) async {
    final image = await createTestImage(width: size, height: size);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  test('同源不同路径共用站点图标，重新打开只读本地图片缓存', () async {
    final bytes = await png(64);
    final requests = <Map<String, dynamic>>[];
    controller.asyncScript = (body, arguments) async {
      requests.add(arguments);
      return CallAsyncJavaScriptResult(value: base64Encode(bytes));
    };
    await icons.capture(controller, url, isCurrent: () => true);
    final site = icons.lookup(url)!;
    expect(site.value, orderedEquals(bytes));
    expect(icons.lookup('https://NEWS.example:443/page'), same(site));
    expect(icons.lookup('https://news.example:444/'), isNot(same(site)));
    expect(icons.lookup('http://news.example/'), isNot(same(site)));
    await icons.capture(
      controller,
      'https://news.example/page',
      isCurrent: () => true,
    );
    expect(requests, [
      {'expectedOrigin': 'https://news.example', 'side': 64},
    ]);

    final restored = BrowserFavicons().lookup(url)!;
    final loaded = Completer<void>();
    restored.addListener(loaded.complete);
    await loaded.future.timeout(const Duration(seconds: 3));
    expect(restored.value, orderedEquals(bytes));
    expect(directory.listSync(recursive: true).whereType<File>(), hasLength(1));
  });

  test('跳转后丢弃旧脚本回执，无效数据不能成为站点图标', () async {
    final bytes = await png(64);
    final pending = Completer<CallAsyncJavaScriptResult?>();
    controller.asyncScript = (_, _) => pending.future;
    var current = true;
    final done = icons.capture(controller, url, isCurrent: () => current);
    current = false;
    pending.complete(CallAsyncJavaScriptResult(value: base64Encode(bytes)));
    await done;
    expect(icons.lookup(url)!.value, isNull);
    for (final invalid in [
      'not-base64',
      base64Encode(await png(128)),
      base64Encode(Uint8List(25000)),
    ]) {
      controller.asyncScript = (_, _) async =>
          CallAsyncJavaScriptResult(value: invalid);
      await icons.capture(controller, url, isCurrent: () => true);
      expect(icons.lookup(url)!.value, isNull);
    }
    expect(directory.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('空页、非网站和含身份信息的地址不请求图标', () async {
    var calls = 0;
    controller.asyncScript = (_, _) async {
      calls++;
      return null;
    };
    for (final address in [
      '',
      'about:blank',
      'file:///local.txt',
      'data:text/plain,test',
      'https://u:p@news.example',
    ]) {
      expect(icons.lookup(address), isNull);
      await icons.capture(controller, address, isCurrent: () => true);
    }
    expect(calls, 0);
  });
}
