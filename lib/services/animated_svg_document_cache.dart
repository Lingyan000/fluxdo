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
    final entries = <(String, bool?), _CachedSvgDoc>{};
    var bytes = 0;
    var parses = 0;
    final queue = Queue<(String, bool, SendPort)>();
    var scheduled = false;
    void evictIfNeeded() {
      while (entries.length > 32 || bytes > 24 << 20) {
        final key = entries.keys.first;
        final removed = entries.remove(key);
        if (removed != null) bytes -= removed.estimatedBytes;
      }
    }

    void drain() {
      if (queue.isEmpty) {
        scheduled = false;
        return;
      }
      final (source, preview, reply) = queue.removeFirst();
      try {
        // 先查找无条件依赖的共享槽 `(source, null)`，再查找有时间依赖的独立槽 `(source, preview)`。
        (String, bool?) cacheKey = (source, null);
        var entry = entries.remove(cacheKey);
        if (entry == null) {
          cacheKey = (source, preview);
          entry = entries.remove(cacheKey);
        }
        if (entry != null) {
          bytes -= entry.estimatedBytes;
        } else {
          parses++;
          final document = SvgParser.parse(
            SvgUtils.normalizeForAnimation(source),
          );
          applySvgTheme(document);
          final animations = parseSvgAnimations(document);
          // 在后台 isolate 预先完成静态 CSS 预求值与任意深度递归静态子树分析，
          // 产物均为纯 Dart 结构，经 SendPort 复制到 UI isolate 零首帧分析开销。
          FluxdoSvgRenderExtension.prepareDocument(document, animations);
          final hasTimingDependencies = animations.any(
            (a) => a.beginConditions.isNotEmpty || a.endConditions.isNotEmpty,
          );
          final timeline = SvgAnimationTimeline(
            animations: animations,
            rootNode: document.root,
          );
          // 存在 syncbase / event 依赖的时间轴是有状态的，倒退 seek 可能残留旧触发态，
          // 按 `(source, preview)` 从干净基线分别缓存；无依赖文档则共享同一份时间轴。
          cacheKey = hasTimingDependencies ? (source, preview) : (source, null);
          entry = _CachedSvgDoc(
            document: document,
            animations: animations,
            timeline: timeline,
            previewTime: svgPreviewTime(animations),
            estimatedBytes: source.length * 12,
          );
        }

        final targetTime = preview ? entry.previewTime : Duration.zero;
        if (entry.lastSeekTime != targetTime) {
          entry.timeline.seek(targetTime);
          entry.lastSeekTime = targetTime;
        }
        // 仅在 seek 成功后才写回缓存；若 seek 抛出异常，半修改条目直接丢弃不污染后续请求。
        entries[cacheKey] = entry;
        bytes += entry.estimatedBytes;
        evictIfNeeded();
        // send 同步复制纯 Dart 图；仅传输 (document, animations)，不带 timeline 与 ui.Picture。
        reply.send((entry.document, entry.animations));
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

class _CachedSvgDoc {
  _CachedSvgDoc({
    required this.document,
    required this.animations,
    required this.timeline,
    required this.previewTime,
    required this.estimatedBytes,
  });

  final SvgDocument document;
  final List<SmilAnimation> animations;
  final SvgAnimationTimeline timeline;
  final Duration previewTime;
  final int estimatedBytes;
  Duration? lastSeekTime;
}

class _SvgParserMemoryObserver extends WidgetsBindingObserver {
  @override
  void didHaveMemoryPressure() => AnimatedSvgDocumentCache.clear();
}
