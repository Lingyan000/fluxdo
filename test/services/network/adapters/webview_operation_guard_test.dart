import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/adapters/webview_http_adapter.dart';
import 'package:fluxdo/services/network/adapters/webview_operation_guard.dart';
import 'package:fluxdo/services/network/adapters/webview_request_codec.dart';

void main() {
  test('发送卡住时取消会停止传输并取消上游订阅，迟到结果不再发送', () async {
    final cancel = Completer<void>();
    final pending = Completer<void>();
    var cancelled = false;
    var sends = 0;
    final stream = StreamController<Uint8List>(
      onCancel: () {
        cancelled = true;
      },
    );
    final error = StateError('取消');
    final guard = WebViewOperationGuard(
      timeout: const Duration(seconds: 2),
      timeoutError: TimeoutException('超时'),
      cancel: cancel.future,
      cancelError: error,
    );
    final result = WebViewRequestCodec.pipe(
      stream.stream,
      useBase64: true,
      guard: guard,
      send: (_) {
        sends++;
        return pending.future;
      },
    );
    final check = expectLater(result, throwsA(same(error)));
    stream.add(Uint8List(100000));
    await Future<void>.delayed(Duration.zero);
    cancel.complete();
    await check;
    expect(cancelled, isTrue);
    pending.complete();
    await Future<void>.delayed(Duration.zero);
    expect(sends, 1);
    guard.dispose();
    await stream.close();
  });

  test('原生发送永不返回也受整体截止时间限制', () async {
    final timeout = TimeoutException('截止');
    final guard = WebViewOperationGuard(
      timeout: const Duration(milliseconds: 20),
      timeoutError: timeout,
      cancelError: StateError('取消'),
    );
    await expectLater(
      WebViewRequestCodec.pipe(
        Stream.value(Uint8List(3)),
        useBase64: true,
        guard: guard,
        send: (_) => Completer<void>().future,
      ),
      throwsA(same(timeout)),
    );
    guard.dispose();
  });

  test('上游没有下一块时取消也能打断等待', () async {
    final cancel = Completer<void>();
    final stream = StreamController<Uint8List>();
    final guard = WebViewOperationGuard(
      timeout: const Duration(seconds: 2),
      timeoutError: TimeoutException('截止'),
      cancel: cancel.future,
      cancelError: StateError('取消'),
    );
    final check = expectLater(
      WebViewRequestCodec.pipe(
        stream.stream,
        useBase64: false,
        guard: guard,
        send: (_) async {},
      ),
      throwsStateError,
    );
    cancel.complete();
    await check;
    guard.dispose();
    await stream.close();
  });

  test('页面报告传输失败立即停止，后续操作不执行', () async {
    final guard = WebViewOperationGuard(
      timeout: const Duration(seconds: 2),
      timeoutError: TimeoutException('截止'),
      cancelError: StateError('取消'),
    );
    var ran = false;
    guard.stop(StateError('页面拒绝块'));
    await expectLater(
      guard.run(() async {
        ran = true;
      }),
      throwsStateError,
    );
    expect(ran, isFalse);
    guard.dispose();
  });

  test('生产页面清理脚本释放块并关闭端口，迟到消息不再写入', () async {
    // 安装完整的请求体桥，连同取消记录和端口消息处理一起验证。
    final script = WebViewHttpAdapter.requestBodyBridgeInstallScriptForTesting;
    final process = await Process.start('node', []);
    final out = process.stdout.transform(utf8.decoder).join();
    final err = process.stderr.transform(utf8.decoder).join();
    process.stdin.write('''
const assert = require('node:assert/strict');
let receive;
const window = {
  addEventListener(type, handler) {
    if (type === 'message') receive = handler;
  }
};
$script
for (const id of ['partial', 'complete']) {
  let closed = 0;
  const port = {close() { closed++; }, postMessage() {}};
  receive({data: '__fluxdo:body:' + id, ports: [port]});
  const state = window.__fluxdoRequestBodyTransfers.get(id);
  const chunk = {data: new Uint8Array(100)};
  const complete = {data: JSON.stringify({kind: 'complete'})};
  port.onmessage(chunk);
  assert.equal(state.chunks.length, 1);
  if (id === 'complete') {
    port.onmessage(complete);
    assert.equal(state.body.size, 100);
  }
  window.__fluxdoDiscardRequestBody(id);
  window.__fluxdoDiscardRequestBody(id);
  port.onmessage(chunk);
  assert.equal(state.chunks.length, 0);
  port.onmessage(complete);
  assert.equal(closed, 1);
  assert.equal(state.discarded, true);
  assert.equal(state.chunks.length, 0);
  assert.equal(state.body, null);
  assert.equal(window.__fluxdoRequestBodyTransfers.size, 0);
}
''');
    await process.stdin.close();
    expect(await process.exitCode, 0, reason: await err);
    await out;
  });
}
