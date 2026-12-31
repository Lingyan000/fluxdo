import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/mention_user.dart';

/// 搜索用户的数据源类型。查询失败应抛出异常，空结果仅表示没有匹配项。
typedef MentionDataSource = Future<MentionSearchResult> Function(String term);

/// 一次提及查询。换词或关闭时立即废弃整次查询，退格回同一关键词也不复用旧请求。
class MentionLookup {
  MentionLookup({
    required this.term,
    required Duration debounce,
    required this._dataSource,
    required this._onChanged,
  }) {
    _timer = Timer(debounce, _search);
  }

  final String term;
  final MentionDataSource _dataSource;
  final VoidCallback _onChanged;
  late final Timer _timer;
  bool _cancelled = false;
  bool _loading = true;
  bool _failed = false;
  List<MentionItem> _items = const [];

  List<MentionItem> get items => _items;

  void cancel() {
    _cancelled = true;
    _timer.cancel();
  }

  Future<void> _search() async {
    _loading = true;
    _failed = false;
    _onChanged();
    try {
      final result = await _dataSource(term);
      if (_cancelled) return;
      _items = result.items;
    } catch (_) {
      if (_cancelled) return;
      _failed = true;
    }
    _loading = false;
    _onChanged();
  }

  void retry() {
    if (!_cancelled && _failed) unawaited(_search());
  }
}

/// 源码和富文本编辑器共用的提及候选状态。
class MentionLookupStatus extends StatelessWidget {
  const MentionLookupStatus({super.key, required this.lookup});

  final MentionLookup lookup;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    if (lookup._loading) {
      return FluxLinearProgress(
        trackColor: FluxSwatches.transparent,
        color: colors.primary,
      );
    }
    return SingleChildScrollView(
      child: lookup._failed
          ? FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: lookup.retry,
              child: Text(context.l10n.common_loadFailedTapRetry),
            )
          : Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                lookup.term.isEmpty
                    ? context.l10n.mention_searchHint
                    : context.l10n.mention_noUserFound,
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            ),
    );
  }
}
