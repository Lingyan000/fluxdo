import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:fluxdo/services/network/adapters/webview_response_codec.dart';

import '../../../support/webview_messenger.dart';

/// 运行生产代码生成的 JS，而非另写一份编码器，验证真实发送格式。
Future<Map<String, dynamic>> runSender({
  required bool useBase64,
  required List<List<int>> buffers,
  bool rejectTransfer = false,
}) async {
  final script =
      '''
const requestId = 'response-test';
const messages = [];
let transferAttempts = 0;
const responsePort = {
  postMessage(payload, transfer) {
    if (transfer) {
      transferAttempts++;
      if ($rejectTransfer) throw new Error('不支持转移');
    }
    if ($useBase64 && typeof payload !== 'string') {
      throw new Error('当前端口不支持 ArrayBuffer');
    }
    messages.push(typeof payload === 'string'
      ? JSON.parse(payload)
      : {kind: 'binary', data: Array.from(new Uint8Array(payload))});
  }
};
${WebViewResponseCodec.buildSenderScript(useBase64: useBase64)}
for (const bytes of ${jsonEncode(buffers)}) {
  sendBuffer(Uint8Array.from(bytes).buffer);
}
console.log(JSON.stringify({messages, transferAttempts}));
''';
  // 使用 stdin，避免大图回归数据超过操作系统命令行长度限制。
  final process = await Process.start('node', const []);
  final stdoutFuture = process.stdout.transform(utf8.decoder).join();
  final stderrFuture = process.stderr.transform(utf8.decoder).join();
  process.stdin.write(script);
  await process.stdin.close();
  final exitCode = await process.exitCode;
  final output = await stdoutFuture;
  final errors = await stderrFuture;
  expect(exitCode, 0, reason: errors);
  return jsonDecode(output) as Map<String, dynamic>;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 运行插件真正分配的端口与下载脚本。仅 Android 原生端口可声明支持二进制。
  for (final platform in TargetPlatform.values.where(
    (p) => p != TargetPlatform.fuchsia,
  )) {
    final android = platform == TargetPlatform.android;
    for (final capability in android ? [true, false, null] : [null]) {
      test('${platform.name} 端口能力 $capability 决定二进制传输格式', () async {
        final native = WebViewMessenger(platform);
        native.respond = (_, call) =>
            call.method == 'createPort' ? capability : null;
        final page = WebViewPlatform.instance.background(WebViewConfig());
        await page.start();
        addTearDown(page.close);
        final channel = (await page.controller!.createWebMessageChannel())!;
        expect(native.calls('createPort'), hasLength(android ? 1 : 0));
        expect(channel.supportsArrayBuffer, capability == true);
        final sent = await runSender(
          useBase64: !channel.supportsArrayBuffer,
          buffers: [
            [0, 255],
          ],
        );
        final message = (sent['messages'] as List).single as Map;
        expect(message['kind'], capability == true ? 'binary' : 'chunk');
        channel.dispose();
        await channel.port2.close();
        expect(native.calls('port'), hasLength(capability == null ? 0 : 1));
      });
    }
  }

  group('真实 JS 发送器与 Dart 接收器往返', () {
    for (final length in [
      0,
      1,
      2,
      3,
      256,
      WebViewResponseCodec.chunkSize - 1,
      WebViewResponseCodec.chunkSize,
      WebViewResponseCodec.chunkSize + 1,
      1024 * 1024 + 7,
    ]) {
      test('字符串降级 $length 字节保持完整且消息有界', () async {
        final original = List<int>.generate(length, (i) => i % 256);
        final result = await runSender(useBase64: true, buffers: [original]);
        final messages = result['messages'] as List;
        final restored = BytesBuilder(copy: false);
        for (final value in messages) {
          final message = value as Map;
          expect(message['kind'], 'chunk');
          expect(message['requestId'], 'response-test');
          final bytes = WebViewResponseCodec.decodeChunk(message)!;
          expect(
            bytes.length,
            lessThanOrEqualTo(WebViewResponseCodec.chunkSize),
          );
          expect((message['data'] as String).length, lessThanOrEqualTo(32768));
          restored.add(bytes);
        }
        expect(restored.takeBytes(), orderedEquals(original));
        expect(result['transferAttempts'], 0);
        expect(
          messages.length,
          (length / WebViewResponseCodec.chunkSize).ceil(),
        );
      });
    }

    test('多个网络块按序拼接，空块不发送', () async {
      final result = await runSender(
        useBase64: true,
        buffers: [
          [],
          [0, 255],
          [],
          [128],
          [1, 2, 3],
          [],
        ],
      );
      final messages = result['messages'] as List;
      expect(messages, hasLength(3));
      expect(
        messages.expand((m) => WebViewResponseCodec.decodeChunk(m as Map)!),
        orderedEquals([0, 255, 128, 1, 2, 3]),
      );
    });

    for (final rejectTransfer in [false, true]) {
      test('支持二进制时保持转移失败回退（$rejectTransfer）', () async {
        final result = await runSender(
          useBase64: false,
          buffers: [
            [],
            [0, 128, 255],
          ],
          rejectTransfer: rejectTransfer,
        );
        expect(result['messages'], [
          {
            'kind': 'binary',
            'data': [0, 128, 255],
          },
        ]);
        expect(result['transferAttempts'], 1);
      });
    }
  });

  group('响应协议校验', () {
    test('控制消息仍由原响应桥处理', () {
      for (final kind in ['ready', 'headers', 'complete', 'error']) {
        expect(WebViewResponseCodec.decodeChunk({'kind': kind}), isNull);
      }
    });

    test('损坏的数据块报错而不是静默截断图片', () {
      for (final message in [
        {'kind': 'chunk', 'encoding': 'unknown', 'data': 'AA=='},
        {'kind': 'chunk', 'encoding': 'base64', 'data': 42},
        {'kind': 'chunk', 'encoding': 'base64', 'data': '!invalid!'},
        {
          'kind': 'chunk',
          'encoding': 'base64',
          'data': base64Encode(Uint8List(WebViewResponseCodec.chunkSize + 1)),
        },
      ]) {
        expect(
          () => WebViewResponseCodec.decodeChunk(message),
          throwsFormatException,
        );
      }
    });
  });
}
