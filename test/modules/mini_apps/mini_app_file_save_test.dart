import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_file_save.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_host_events.dart';
import 'package:fluxdo/services/public_file_channel.dart';
import 'package:fluxdo/utils/platform_utils.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.directory);
  final Directory directory;

  @override
  Future<String> getTemporaryPath() async => directory.path;
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('com.fluxdo/public_file');
  const name = '动态头像.svg';
  const limit = MiniAppHostEvents.fileChunkBytes;
  late Uint8List bytes;
  late Directory temp;
  late PathProviderPlatform paths;
  late List<MethodCall> calls;
  late bool cancel;

  setUp(() async {
    bytes = utf8.encode('<svg><title>头像</title><animate dur="2s"/></svg>');
    temp = await Directory.systemTemp.createTemp('mini-app-file-test-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(temp);
    PlatformUtils.debugDesktopOverride = false;
    PublicFileChannel.debugPlatformOverride = TargetPlatform.android;
    calls = [];
    cancel = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      expect(call.arguments['fileName'], name);
      final file = File(call.arguments['sourcePath'] as String);
      expect(listEquals(await file.readAsBytes(), bytes), isTrue);
      return cancel ? null : {'uri': 'content://saved', 'displayName': name};
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    PublicFileChannel.debugPlatformOverride = null;
    PlatformUtils.debugDesktopOverride = null;
    PathProviderPlatform.instance = paths;
    await temp.delete(recursive: true);
  });

  Future<Object?> read(int offset) async {
    if (offset == bytes.length) return {'done': true, 'offset': offset};
    return {
      'done': false,
      'offset': offset,
      'base64': base64Encode(
        Uint8List.sublistView(
          bytes,
          offset,
          (offset + limit).clamp(0, bytes.length),
        ),
      ),
    };
  }

  Future<bool> save({
    Map? metadata,
    bool Function()? isCurrent,
    Future<Object?> Function(int)? readChunk,
  }) => saveMiniAppFile(
    metadata ?? {'name': name, 'size': bytes.length},
    isCurrent: isCurrent ?? () => true,
    readChunk: readChunk ?? read,
  );

  test('系统另存为收到原始 SVG，保存和取消后都清理临时文件', () async {
    expect(
      await save(metadata: {'name': name, 'size': bytes.length.toDouble()}),
      isTrue,
    );
    expect(temp.listSync(), isEmpty);
    cancel = true;
    expect(await save(metadata: {'name': name, 'size': null}), isFalse);
    expect(calls.map((call) => call.method), ['saveAs', 'saveAs']);
    expect(temp.listSync(), isEmpty);
  });

  test('超过 8 MiB 的文件写完一块再拉下一块，最后一块可不满', () async {
    bytes = utf8.encode('<svg><desc>${'中' * 3000000}</desc></svg>');
    var chunks = 0;
    final saved = await save(
      readChunk: (offset) async {
        final file = File('${temp.listSync().single.path}/$name');
        expect(await file.length(), offset);
        if (offset < bytes.length) chunks++;
        return read(offset);
      },
    );
    expect(saved, isTrue);
    expect(chunks, (bytes.length + limit - 1) ~/ limit);
    expect(calls.single.method, 'saveAs');
    expect(temp.listSync(), isEmpty);
  });

  test('分块读取时页面失效则停止写入，清理残留且不打开面板', () async {
    bytes = Uint8List(limit + 1);
    var current = true;
    final saved = await save(
      isCurrent: () => current,
      readChunk: (offset) async {
        if (offset != 0) current = false;
        return read(offset);
      },
    );
    expect(saved, isFalse);
    expect(calls, isEmpty);
    expect(temp.listSync(), isEmpty);
  });

  test('路径越界、错位、超长或中途截断均不导出', () async {
    for (final value in [
      '../a.svg',
      r'..\a.svg',
      'NUL.svg',
      'a\u202Eexe.svg',
    ]) {
      await expectLater(save(metadata: {'name': value}), throwsFormatException);
    }
    for (final invalidSize in [0, -1, 2.5, double.infinity, '1']) {
      await expectLater(
        save(metadata: {'name': name, 'size': invalidSize}),
        throwsFormatException,
      );
    }
    for (final part in [
      null,
      {'done': true, 'offset': 0},
      {'done': false, 'offset': 1, 'base64': 'YQ=='},
      for (final data in [null, '', '!', 'a' * (limit * 2)])
        {'done': false, 'offset': 0, 'base64': data},
    ]) {
      await expectLater(
        save(readChunk: (_) async => part),
        throwsFormatException,
      );
    }
    await expectLater(
      save(metadata: {'name': name, 'size': bytes.length + 1}),
      throwsFormatException,
    );
    expect(calls, isEmpty);
    expect(temp.listSync(), isEmpty);
  });
}
