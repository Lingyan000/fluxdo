import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

class _Backend implements WebViewBackend<Object> {
  @override
  final controller = Object();
  final created = Completer<void>();
  void Function()? onCreate;
  bool failClose = false;
  int starts = 0;
  int releases = 0;

  @override
  Future<void> start() {
    starts++;
    onCreate?.call();
    return created.future;
  }

  @override
  Future<void> close() async {
    releases++;
    if (failClose) throw StateError('原生释放失败');
  }
}

void main() {
  test('尚未启动就关闭不会创建资源，也不能复用已关闭会话', () async {
    final backend = _Backend();
    final session = WebViewSession(backend);
    await session.close();
    expect(session.controller, isNull);
    await expectLater(session.start(), throwsStateError);
    expect(backend.starts, 0);
    expect(backend.releases, 0);
  });

  test('原生创建回调内同步请求关闭，等创建成功才释放', () async {
    final backend = _Backend();
    final session = WebViewSession(backend);
    late Future<void> close;
    backend.onCreate = () {
      expect(session.controller, same(backend.controller));
      close = session.close();
      expect(session.acceptsEvents, isFalse);
    };
    final start = session.start();
    expect(session.close(), same(close));
    await Future<void>.delayed(Duration.zero);
    expect(backend.releases, 0);
    backend.created.complete();
    await start;
    await close;
    expect(backend.releases, 1);
    expect(session.controller, isNull);
  });

  test('启动失败即使调用方没有拿到控制器也会自动回滚', () async {
    final backend = _Backend();
    final session = WebViewSession(backend);
    final failure = expectLater(session.start(), throwsStateError);
    backend.created.completeError(StateError('初始化导航失败'));
    await failure;
    await Future<void>.delayed(Duration.zero);
    expect(backend.releases, 1);
    expect(session.controller, isNull);
    await session.close();
    expect(backend.releases, 1);
  });

  test('创建失败仍回滚一次，保留原始启动错误', () async {
    final backend = _Backend();
    final session = WebViewSession(backend);
    final error = StateError('启动失败');
    final failure = expectLater(session.start(), throwsA(same(error)));
    final closing = session.close();
    backend.created.completeError(error);
    await failure;
    await closing;
    await session.close();
    expect(backend.releases, 1);
  });

  test('销毁失败后允许重试，但不能再启用旧页面或继续派发事件', () async {
    final backend = _Backend()..failClose = true;
    final session = WebViewSession(backend);
    backend.created.complete();
    await session.start();
    final first = session.close();
    expect(session.close(), same(first));
    await expectLater(first, throwsStateError);
    expect(session.acceptsEvents, isFalse);
    await expectLater(session.start(), throwsStateError);
    backend.failClose = false;
    final retry = session.close();
    expect(session.close(), same(retry));
    await retry;
    await session.close();
    expect(backend.starts, 1);
    expect(backend.releases, 2);
  });
}
