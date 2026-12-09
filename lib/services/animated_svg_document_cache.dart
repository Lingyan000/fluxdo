// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:collection';
import 'dart:isolate';

import 'package:flutter/widgets.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_animation.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';
import 'package:full_svg_flutter/src/animation/svg_parser.dart';
import 'package:full_svg_flutter/src/animation/svg_theme_apply.dart';

import '../utils/svg_animation_parser.dart';
import '../utils/svg_animation_timeline.dart';
import '../utils/svg_utils.dart';
import 'svg_render_hooks.dart';

typedef SvgPlaybackDocument = (SvgDocument, List<SmilAnimation>);

/// 单个后台解析器按内容复用 DOM；消息传递为每个视图复制独立对象图，
/// 因此预览剪层、播放 seek 与另一视图暂停不会互相污染。
/// 工作队列串行，避免一屏多图同时开 isolate 抢占 CPU。
abstract final class AnimatedSvgDocumentCache {
  static Future<SendPort>? _worker;
  static SendPort? _port;
  static Isolate? _isolate;
  static final _memoryObserver = _SvgParserMemoryObserver();
  static bool _observing = false;

  static Future<SendPort> _start() async {
    final ready = ReceivePort();
    _isolate = await Isolate.spawn(_run, ready.sendPort);
    final port = await ready.first as SendPort;
    ready.close();
    _port = port;
    return port;
  }

  static Future<SvgPlaybackDocument> load(
    String source, {
    bool preview = false,
  }) async {
    if (!_observing) {
      WidgetsBinding.instance.addObserver(_memoryObserver);
      _observing = true;
    }
    final port = _port ?? await (_worker ??= _start());
    final reply = ReceivePort();
    port.send((source, preview, reply.sendPort));
    try {
      final result = await reply.first.timeout(const Duration(seconds: 30));
      if (result is SvgPlaybackDocument) return result;
      throw StateError('SVG 解析失败: $result');
    } on TimeoutException {
      if (identical(port, _port)) {
        _isolate?.kill(priority: Isolate.immediate);
        _isolate = null;
        _port = null;
        _worker = null;
      }
      rethrow;
    } finally {
      reply.close();
    }
  }

  static void clear() => _port?.send('clear');

  @visibleForTesting
  static Future<int> parseCount() async {
    final port = _port ?? await (_worker ??= _start());
    final reply = ReceivePort();
    port.send(reply.sendPort);
    final count = await reply.first as int;
    reply.close();
    return count;
  }

  static void _run(SendPort ready) {
    final requests = ReceivePort();
    ready.send(requests.sendPort);
    final entries = <String, SvgPlaybackDocument>{};
    var bytes = 0;
    var parses = 0;
    final queue = Queue<(String, bool, SendPort)>();
    var scheduled = false;
    void drain() {
      if (queue.isEmpty) {
        scheduled = false;
        return;
      }
      final (source, preview, reply) = queue.removeFirst();
      try {
        var entry = entries.remove(source);
        if (entry == null) {
          parses++;
          final document = SvgParser.parse(
            SvgUtils.normalizeForAnimation(source),
          );
          applySvgTheme(document);
          final animations = parseSvgAnimations(document);
          // 在后台 isolate 预先完成静态 CSS 预求值与任意深度递归静态子树分析，
          // 产物均为纯 Dart 结构，经 SendPort 复制到 UI isolate 零首帧分析开销。
          FluxdoSvgRenderExtension.prepareDocument(document, animations);
          entry = (document, animations);
          bytes += source.length * 12;
        }
        entries[source] = entry;
        while (entries.length > 16 || bytes > 16 << 20) {
          final key = entries.keys.first;
          entries.remove(key);
          bytes -= key.length * 12;
        }
        final (document, animations) = entry;
        SvgAnimationTimeline(
          animations: animations,
          rootNode: document.root,
        ).seek(preview ? svgPreviewTime(animations) : Duration.zero);
        // send 同步复制纯 Dart 图；后台缓存从未参与绘制，不含 ui.Picture。
        reply.send(entry);
      } catch (error) {
        reply.send(error.toString());
      }
      Timer.run(drain);
    }

    requests.listen((message) {
      if (message == 'clear') {
        entries.clear();
        bytes = 0;
        return;
      }
      if (message is SendPort) {
        message.send(parses);
        return;
      }
      final request = message as (String, bool, SendPort);
      // 用户点击播放、大图优先于尚未开始的列表预览，只等待正在解析的一张。
      if (request.$2) {
        queue.addLast(request);
      } else {
        queue.addFirst(request);
      }
      if (!scheduled) {
        scheduled = true;
        Timer.run(drain);
      }
    });
  }
}

class _SvgParserMemoryObserver extends WidgetsBindingObserver {
  @override
  void didHaveMemoryPressure() => AnimatedSvgDocumentCache.clear();
}
