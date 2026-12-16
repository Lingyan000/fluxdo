import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'network/webview/shared_browser_resource.dart';
import 'windows_webview_environment_service.dart';

/// 与站点页面隔离。只有随包脚本可以执行，用户源码始终是参数。
class DiagramRenderer {
  static const graphvizEngines = [
    'dot',
    'neato',
    'circo',
    'fdp',
    'osage',
    'twopi',
  ];

  static final _pages = SharedBrowserResource<_DiagramPage>(
    create: _DiagramPage.create,
    destroy: (page) => page.view.dispose(),
    idleTimeout: const Duration(seconds: 20),
  );

  static Future<Uint8List> render({
    required String source,
    required String? engine,
    required bool dark,
    required Future<void> cancelled,
  }) async {
    if (source.length > 50000) throw const FormatException();
    final lease = await _pages.acquire(exclusive: true, cancelled: cancelled);
    try {
      return await lease.value
          .draw(source, engine, dark)
          .timeout(const Duration(seconds: 12));
    } on FormatException {
      // 输入的语法错误不影响后续任务。
      rethrow;
    } catch (_) {
      lease.invalidate(failWaiters: false);
      rethrow;
    } finally {
      lease.release();
    }
  }
}

String _unpack(Uint8List data) => utf8.decode(gzip.decode(data));

class _DiagramPage {
  _DiagramPage(this.view, this.controller, this.script);
  final HeadlessInAppWebView view;
  final InAppWebViewController controller;
  final String script;
  final _loaded = <String>{};

  static Future<_DiagramPage> create() async {
    final shell = await rootBundle.loadString('assets/diagrams/index.html');
    final script = await rootBundle.loadString('assets/diagrams/render.js');
    final ready = Completer<InAppWebViewController>();
    final view = HeadlessInAppWebView(
      webViewEnvironment: WindowsWebViewEnvironmentService.instance.environment,
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        isInspectable: false,
        blockNetworkLoads: true,
        allowFileAccess: false,
        allowContentAccess: false,
        useShouldOverrideUrlLoading: true,
      ),
      initialData: InAppWebViewInitialData(data: shell),
      shouldOverrideUrlLoading: (_, action) async => ready.isCompleted
          ? NavigationActionPolicy.CANCEL
          : NavigationActionPolicy.ALLOW,
      onLoadStop: (controller, _) async {
        if (ready.isCompleted) return;
        try {
          // 初始空白页也可能发出加载完成通知，须等待带有离线策略的页面。
          final isolated = await controller.evaluateJavascript(
            source: '''document.querySelector('meta[http-equiv="Content-Security-Policy"]') !== null''',
          );
          if (isolated == true && !ready.isCompleted) {
            ready.complete(controller);
          }
        } catch (error) {
          if (!ready.isCompleted) ready.completeError(error);
        }
      },
    );
    try {
      await view.run().timeout(const Duration(seconds: 8));
      final controller = await ready.future.timeout(const Duration(seconds: 8));
      return _DiagramPage(view, controller, script);
    } catch (_) {
      await view.dispose();
      rethrow;
    }
  }

  Future<Uint8List> draw(String source, String? engine, bool dark) async {
    final name = engine == null ? 'mermaid-11.15.0' : 'viz-3.0.1';
    if (!_loaded.contains(name)) {
      final bytes = await rootBundle.load('assets/diagrams/$name.js.gz');
      final bundle = await compute(_unpack, Uint8List.sublistView(bytes));
      await controller.evaluateJavascript(source: '$bundle\n;true;');
      _loaded.add(name);
    }
    final result = await controller.callAsyncJavaScript(
      functionBody: script,
      arguments: {
        'source': source,
        'engine':
            engine == null || DiagramRenderer.graphvizEngines.contains(engine)
            ? engine ?? ''
            : 'dot',
        'dark': dark,
      },
    );
    final data = result?.value;
    if (data is Map) {
      if (data['png'] case final String png) return base64Decode(png);
      if (data['error'] case final String error) throw FormatException(error);
    }
    throw StateError('图表渲染未返回图片');
  }
}
