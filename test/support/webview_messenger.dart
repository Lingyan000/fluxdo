import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

/// 用真实插件的通道投递原生事件，只替换嵌入引擎的一侧。
class WebViewMessenger {
  WebViewMessenger(TargetPlatform platform) {
    final previous = WebViewPlatform.instance;
    WebViewPlatform.instance = WebViewPlatform();
    debugDefaultTargetPlatformOverride = platform;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(engine, (call) async {
      if (call.method == 'close') {
        closed.add(call.arguments as int);
        return null;
      }
      expect(call.method, 'create');
      final params = call.arguments as Map;
      final id = params['id'] as int;
      created[id] = params;
      messenger.setMockMethodCallHandler(channel(id), (call) async {
        sent.add((id: id, call: call));
        return respond?.call(id, call);
      });
      return create == null ? id + 100 : create!(id);
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      WebViewPlatform.instance = previous;
      messenger.setMockMethodCallHandler(engine, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      for (final id in created.keys) {
        messenger.setMockMethodCallHandler(channel(id), null);
      }
    });
  }
  static const engine = MethodChannel('fluxdo/webview');
  static const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final created = <int, Map>{};
  final closed = <int>[];
  final sent = <({int id, MethodCall call})>[];
  FutureOr<Object?> Function(int id, MethodCall call)? respond;
  Future<int> Function(int id)? create;
  int get id => created.keys.last;
  MethodChannel channel(int id) => MethodChannel('fluxdo/webview/$id');

  List<MethodCall> calls(String method) => [
    for (final packet in sent)
      if (packet.call.method == method) packet.call,
  ];

  Future<({bool handled, Object? result})> event(
    String method,
    Object? value, {
    int? page,
  }) async {
    ByteData? bytes;
    await messenger.handlePlatformMessage(
      channel(page ?? id).name,
      codec.encodeMethodCall(MethodCall(method, value)),
      (reply) => bytes = reply,
    );
    return (
      handled: bytes != null,
      result: bytes == null ? null : codec.decodeEnvelope(bytes!),
    );
  }
}
