import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_file_queue.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_file_reader.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_file_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(MetaversePluginFileReader.channel, null);
  });

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  ]) {
    test('授权文件通过平台读取并保留字节 $platform', () async {
      debugDefaultTargetPlatformOverride = platform;
      final uri = Uri.parse(
        platform == TargetPlatform.android
            ? 'content://documents/document/123'
            : 'file:///Documents/%E6%8F%92%E4%BB%B6.fluxplugin',
      );
      messenger.setMockMethodCallHandler(MetaversePluginFileReader.channel, (
        call,
      ) async {
        expect(call.method, 'readFile');
        expect(call.arguments, uri.toString());
        return Uint8List.fromList([1, 2, 3]);
      });
      expect(await MetaversePluginFileReader.read(uri).single, [1, 2, 3]);
    });
  }

  test('平台拒绝权限时向安装队列传播错误', () async {
    messenger.setMockMethodCallHandler(MetaversePluginFileReader.channel, (
      _,
    ) async {
      throw PlatformException(code: 'plugin_file_read', message: 'denied');
    });
    await expectLater(
      MetaversePluginFileReader.read(Uri.parse('content://documents/1'))
          .drain<void>(),
      throwsA(isA<PlatformException>()),
    );
  });

  test('桌面文件使用本地流，中文、空格及井号路径可读取', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final dir = await Directory.systemTemp.createTemp('fluxdo_plugin_file_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/插件 #1.fluxplugin');
    await file.writeAsBytes([1, 2, 3]);
    final bytes = await MetaversePluginFileReader.read(file.uri)
        .expand((value) => value)
        .toList();
    expect(bytes, [1, 2, 3]);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    test('Apple 平台携带 token 透传结构化读取参数，支持并发双读与读中 release ($platform)', () async {
      debugDefaultTargetPlatformOverride = platform;
      final uri = Uri.parse(
        'file:///Documents/%E6%B5%8B%E8%AF%95%20100%25.fluxplugin',
      );
      const token = 'tok-concurrent-1';
      final pendingReads = <Completer<Uint8List>>[];
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(MetaversePluginFileReader.channel, (
        call,
      ) async {
        calls.add(call);
        if (call.method == 'readFile') {
          expect(call.arguments, {'uri': uri.toString(), 'token': token});
          final completer = Completer<Uint8List>();
          pendingReads.add(completer);
          return completer.future;
        }
        if (call.method == 'releaseFile') {
          expect(call.arguments, {'uri': uri.toString(), 'token': token});
          return null;
        }
        return null;
      });

      final firstRead = MetaversePluginFileReader.read(
        uri,
        token: token,
      ).single;
      final secondRead = MetaversePluginFileReader.read(
        uri,
        token: token,
      ).single;
      await Future<void>.delayed(Duration.zero);
      expect(pendingReads, hasLength(2));

      // 读中触发 releaseFile，两个在途读取各自完成并取得完整字节。
      await MetaversePluginFileService.releaseFileForPlatform(
        MetaversePluginFileEntry(uri: uri, token: token),
      );
      pendingReads[0].complete(Uint8List.fromList([10, 20]));
      pendingReads[1].complete(Uint8List.fromList([30, 40]));
      expect(await firstRead, [10, 20]);
      expect(await secondRead, [30, 40]);
      expect(calls.map((c) => c.method).toList(), [
        'readFile',
        'readFile',
        'releaseFile',
      ]);
    });
  }

  test('Android content URI 即使传入 token 仍沿用原有纯 URI 字符串协议', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final uri = Uri.parse('content://documents/document/99');
    messenger.setMockMethodCallHandler(MetaversePluginFileReader.channel, (
      call,
    ) async {
      expect(call.method, 'readFile');
      expect(call.arguments, uri.toString());
      return Uint8List.fromList([7, 8]);
    });
    expect(
      await MetaversePluginFileReader.read(uri, token: 'ignored').single,
      [7, 8],
    );
  });
}
