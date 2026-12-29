import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 远跳前给目标区域两帧准备时间。当前列表保持可见、可操作，
/// 新格子直接建在原网格里，切换时复用它们的图片、语义和布局。
class EmojiGridCache extends ValueNotifier<({double start, double end})?> {
  EmojiGridCache() : super(null);

  static const margin = 48.0;

  Future<void> prepare(
    double top,
    double height, {
    required bool Function() active,
  }) async {
    final start = math.max(0.0, top - margin);
    final extent = top + height + margin - start;
    for (var step = 1; step <= 2; step++) {
      value = (start: start, end: start + extent * step / 3);
      await WidgetsBinding.instance.endOfFrame;
      // 新的点击或拖动已接管，不能继续为旧目标扩容。
      if (!active()) return;
    }
  }
}

/// 仅替离屏的等高网格扩展缓存区，保留原滚动范围，不参与屏幕绘制或命中。
class CachedEmojiGrid extends SingleChildRenderObjectWidget {
  const CachedEmojiGrid({super.key, required this.cache, required super.child});
  final EmojiGridCache cache;

  @override
  RenderCachedEmojiGrid createRenderObject(BuildContext context) =>
      RenderCachedEmojiGrid(cache);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderCachedEmojiGrid renderObject,
  ) {
    renderObject.cache = cache;
  }
}

class RenderCachedEmojiGrid extends RenderProxySliver {
  RenderCachedEmojiGrid(this._cache);
  EmojiGridCache _cache;

  set cache(EmojiGridCache value) {
    if (value == _cache) return;
    if (attached) _cache.removeListener(markNeedsLayout);
    _cache = value;
    if (attached) _cache.addListener(markNeedsLayout);
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _cache.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _cache.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void performLayout() {
    final range = _cache.value;
    final previous = geometry;
    if (range == null ||
        previous == null ||
        previous.cacheExtent > 0 ||
        constraints.remainingCacheExtent > 0 &&
            constraints.scrollOffset < previous.scrollExtent) {
      return super.performLayout();
    }
    final origin = constraints.precedingScrollExtent;
    final start = math.max(0.0, range.start - origin);
    final end = math.min(previous.scrollExtent, range.end - origin);
    if (end <= start) return super.performLayout();
    child!.layout(
      constraints.copyWith(
        scrollOffset: start,
        cacheOrigin: 0,
        remainingCacheExtent: end - start,
        remainingPaintExtent: 0,
      ),
      parentUsesSize: true,
    );
    // 不能消耗当前可见区域的缓存预算。
    geometry = child!.geometry!.copyWith(cacheExtent: 0);
  }
}
