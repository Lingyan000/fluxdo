import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/topic.dart';
import '../../providers/preferences_provider.dart';
import '../../utils/load_more_coordinator.dart';
import '../../utils/topic_keyword_filter.dart';

/// 分类与标签共用同一套过滤、补页和滚动触底规则。
class FilteredTopicPagination {
  FilteredTopicPagination({
    required this.topics,
    required this.canLoad,
    required this.loadMore,
  });

  final List<Topic> Function() topics;
  final BoolReader canLoad;
  final LoadMoreAction loadMore;
  var _coordinator = TopicLoadMoreCoordinator();
  List<String> _keywords = const [];
  Set<String> _blocked = const {};
  bool _wholeWord = false;

  bool get needsManualLoad => _coordinator.isCoolingDown;

  /// 新查询不能等旧请求返回才开始补页，也不能继承旧的冷却状态。
  void reset() => _coordinator = TopicLoadMoreCoordinator();

  (List<Topic>, int, int) _filter() => TopicKeywordFilter.apply(
    topics(),
    normalizedKeywords: _keywords,
    wholeWord: _wholeWord,
    blockedUsernames: _blocked,
  );

  (List<Topic>, int, int) watch(WidgetRef ref) {
    final keywords = ref.watch(
      preferencesProvider.select((p) => p.normalizedFilterKeywords),
    );
    final blocked = ref.watch(
      preferencesProvider.select((p) => p.normalizedBlockedUsernames),
    );
    final wholeWord = ref.watch(
      preferencesProvider.select((p) => p.topicFilterWholeWord),
    );
    if (!listEquals(_keywords, keywords) ||
        !setEquals(_blocked, blocked) ||
        _wholeWord != wholeWord) {
      _keywords = keywords;
      _blocked = blocked;
      _wholeWord = wholeWord;
      reset();
    }
    final filtered = _filter();
    // 列表全被过滤时没有滚动事件，沿用触底续载上限，达到上限等待用户操作。
    final coordinator = _coordinator;
    if (filtered.$1.isEmpty &&
        canLoad() &&
        !coordinator.isRunning &&
        !coordinator.isCoolingDown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (coordinator == _coordinator && canLoad()) _loadNext();
      });
    }
    return filtered;
  }

  void onScroll(double remaining) {
    if (_coordinator.shouldTriggerForDistance(remaining)) _loadNext();
  }

  void retry() {
    _coordinator.resetCooldown();
    _loadNext();
  }

  void _loadNext() {
    final coordinator = _coordinator;
    coordinator.loadTopicPage(
      loadMore: loadMore,
      hasMore: canLoad,
      isActive: () => coordinator == _coordinator && canLoad(),
      itemCount: () => topics().length,
      visibleItemCount: () => _filter().$1.length,
      hasKeywordFilter: _keywords.isNotEmpty || _blocked.isNotEmpty,
    );
  }
}
