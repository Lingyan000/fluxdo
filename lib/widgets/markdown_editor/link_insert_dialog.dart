import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/semantic_editor.dart' show isSafeSemanticUrl;

import '../../l10n/s.dart';
import '../../models/category.dart';
import '../../models/search_result.dart';
import '../../providers/category_provider.dart';
import '../../services/discourse/discourse_service.dart';
import '../../utils/color_utils.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/url_helper.dart';
import '../common/emoji_text.dart';
import '../common/inline_retry_action.dart';

/// 网址和站内话题共用输入框。选择话题时只补全未手动编辑的链接文字。
/// 为已有富文本选区套链时，使用 [hideTextInput] 保留选区内容和格式。
class LinkInsertDialog extends StatefulWidget {
  final String? initialText;
  final String? initialUrl;
  final bool editing;
  final bool hideTextInput;

  /// 可选话题搜索实现（默认走站点搜索 API，便于测试注入）。
  final Future<List<SearchTopic>> Function(String query)? searchTopics;

  const LinkInsertDialog({
    super.key,
    this.initialText,
    this.initialUrl,
    this.editing = false,
    this.hideTextInput = false,
    this.searchTopics,
  });

  static final _schemePrefixRe = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:');
  static final _strayPercentRe = RegExp(r'%(?![0-9A-Fa-f]{2})');
  static final _percentOrChunkRe = RegExp(r'%[0-9A-Fa-f]{2}|[^%]+');
  static final _controlCharsRe = RegExp(r'[\x00-\x1F\x7F]');

  /// 不把关键词补成单段域名，也不将网址、路径或邮件地址发送给搜索接口。
  static bool _isTopicQuery(String text) {
    if (text.isEmpty ||
        text.startsWith('#') ||
        text.contains('/') ||
        text.contains('@') ||
        _schemePrefixRe.hasMatch(text) ||
        _controlCharsRe.hasMatch(text)) {
      return false;
    }
    final host = text.split(RegExp(r'[?#]')).first;
    if (host.contains(RegExp(r'\s'))) return true;
    return !host.contains('.') &&
        host.toLowerCase() != 'localhost' &&
        !host.startsWith('[');
  }

  /// 规范化链接 URL：
  /// 1. 去除首尾空白；无显式协议且非 `#`/`/` 相对路径时补 `https://`；
  /// 2. 散落 `%`（非合法 `%XX`）编码为 `%25`；
  /// 3. 保留已有 `%XX` 序列，对其余片段执行 `Uri.encodeFull` 编码空格与非 ASCII 字符。
  static String normalizeUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return trimmed;
    final prefixed =
        trimmed.startsWith('#') ||
            trimmed.startsWith('/') ||
            _schemePrefixRe.hasMatch(trimmed)
        ? trimmed
        : 'https://$trimmed';
    final withPercent = prefixed.replaceAllMapped(
      _strayPercentRe,
      (_) => '%25',
    );
    return withPercent.replaceAllMapped(_percentOrChunkRe, (m) {
      final part = m[0]!;
      return part.startsWith('%') ? part : Uri.encodeFull(part);
    });
  }

  /// 校验链接 URL 经规范化后是否合法且安全。
  static bool isValidUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty ||
        _controlCharsRe.hasMatch(trimmed) ||
        _isTopicQuery(trimmed)) {
      return false;
    }
    final normalized = normalizeUrl(trimmed);
    if (!isSafeSemanticUrl(normalized, requireValidUri: true)) return false;
    final uri = Uri.tryParse(normalized);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'http' || scheme == 'https') {
      return uri.host.isNotEmpty && !uri.host.contains('%20');
    }
    if (scheme == 'mailto') {
      return uri.path.contains('@') && uri.path.trim().length > 2;
    }
    return true;
  }

  @override
  State<LinkInsertDialog> createState() => _LinkInsertDialogState();
}

class _LinkInsertDialogState extends State<LinkInsertDialog> {
  late final TextEditingController _textController;
  late final TextEditingController _urlController;
  final _urlFocus = FocusNode();
  final _textFocus = FocusNode();
  final _urlKey = GlobalKey<FormFieldState<String>>();
  String? _autoTitle;
  late String _query;

  Timer? _searchDebounce;
  List<SearchTopic>? _results;
  bool _searching = false;
  bool _searchFailed = false;
  int _searchSeq = 0;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.initialText);
    _urlController = TextEditingController(text: widget.initialUrl);
    _query = _urlController.text.trim();
    _urlController.addListener(_onUrlChanged);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _urlFocus.dispose();
    _textFocus.dispose();
    _textController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  Map<int, Category> _readCategoryMap(BuildContext context) {
    try {
      return ProviderScope.containerOf(
            context,
            listen: false,
          ).read(categoryMapProvider).value ??
          const {};
    } catch (_) {
      return const {};
    }
  }

  bool get _hasLookup =>
      _searchDebounce != null ||
      _searching ||
      _results != null ||
      _searchFailed;

  void _dismissResults() {
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _searchSeq++;
    setState(() {
      _results = null;
      _searching = false;
      _searchFailed = false;
    });
  }

  void _onUrlChanged() {
    final value = _urlController.value;
    final q = value.composing.isCollapsed ? value.text.trim() : '';
    if (_query == q) return;
    _query = q;
    // 输入、清空和选中话题都会立即作废上一轮响应，包括防抖等待期间。
    _dismissResults();
    if (_autoTitle != null && _textController.text == _autoTitle) {
      _textController.clear();
      _autoTitle = null;
    }
    if (!LinkInsertDialog._isTopicQuery(q) || q.characters.length < 2) return;
    _searchDebounce = Timer(const Duration(milliseconds: 400), _searchTopics);
  }

  void _retrySearch() {
    if (_searchFailed) unawaited(_searchTopics());
  }

  Future<void> _searchTopics() async {
    final seq = _searchSeq;
    _searchDebounce = null;
    setState(() {
      _searching = true;
      _searchFailed = false;
    });
    List<SearchTopic>? topics;
    try {
      if (widget.searchTopics != null) {
        topics = await widget.searchTopics!(_query);
      } else {
        final result = await DiscourseService().search(
          query: _query,
          typeFilter: 'topic',
        );
        // 话题信息挂在 posts[].topic 上，按话题去重。
        final seen = <int>{};
        topics = [
          for (final p in result.posts)
            if (p.topic != null && seen.add(p.topic!.id)) p.topic!,
        ];
      }
    } on Exception {
      // 失败后允许重试或继续手动输入网址。
    }
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _searching = false;
      _searchFailed = topics == null;
      _results = topics?.take(6).toList();
    });
  }

  void _selectTopic(SearchTopic t) {
    _urlController.text = UrlHelper.resolveUrl('/t/${t.slug}/${t.id}');
    if (!widget.hideTextInput && _textController.text.trim().isEmpty) {
      _textController.text = t.title;
      _autoTitle = t.title;
    }
  }

  String? _validateUrl(String? input) {
    final text = input?.trim() ?? '';
    if (text.isEmpty) return context.l10n.link_urlRequired;
    if (LinkInsertDialog._isTopicQuery(text)) {
      return context.l10n.link_chooseTopic;
    }
    return LinkInsertDialog.isValidUrl(text)
        ? null
        : context.l10n.editor_invalidLinkUrl;
  }

  void _submit() {
    if (!_urlController.value.composing.isCollapsed ||
        !_textController.value.composing.isCollapsed) {
      return;
    }
    if (!_urlKey.currentState!.validate()) {
      fluxFocusInvalidField(_urlFocus);
      return;
    }
    Navigator.of(context).pop({
      'text': _textController.text,
      'url': LinkInsertDialog.normalizeUrl(_urlController.text),
    });
  }

  Widget _buildTopicMetaRow(
    BuildContext context,
    SearchTopic topic,
    Map<int, Category> categoryMap,
  ) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final category = topic.categoryId != null
        ? categoryMap[topic.categoryId]
        : null;
    final tagNames = [
      for (final tag in topic.tags)
        if (tag.name.trim().isNotEmpty) tag.name.trim(),
    ].take(3).toList();
    if (category == null && tagNames.isEmpty) {
      return const SizedBox.shrink();
    }
    final metaStyle = TextStyle(
      fontSize: 11,
      color: scheme.onSurfaceVariant,
      height: 1.2,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        children: [
          if (category != null) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: ColorUtils.category(category.color, theme),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                category.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: metaStyle,
              ),
            ),
            if (tagNames.isNotEmpty) const SizedBox(width: 8),
          ],
          if (tagNames.isNotEmpty)
            Flexible(
              flex: 2,
              child: Text(
                tagNames.map((name) => '#$name').join(' '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: metaStyle,
              ),
            ),
        ],
      ),
    );
  }

  Widget _topicTitle(BuildContext context, String title) {
    final theme = FluxTheme.of(context);
    final style = theme.text.body.copyWith(color: theme.colors.foreground);
    final match = RegExp(
      RegExp.escape(_query),
      caseSensitive: false,
    ).firstMatch(title);
    if (match == null || title.contains(':')) {
      return EmojiText(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: title.substring(0, match.start)),
          TextSpan(
            text: match[0],
            style: TextStyle(
              color: context.emphasis.selected,
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: title.substring(match.end)),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }

  Widget _suggestions(BuildContext context) {
    if (_searchFailed) return InlineRetryAction(onRetry: _retrySearch);
    final theme = FluxTheme.of(context);
    final topics = _results;
    if (topics == null || topics.isEmpty) {
      return Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 0),
        child: Semantics(
          liveRegion: true,
          child: Text(
            context.l10n.search_noResults,
            style: theme.text.body.copyWith(color: theme.colors.secondary),
          ),
        ),
      );
    }
    final categories = _readCategoryMap(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, topic) in topics.indexed) ...[
            if (index != 0) const FluxDivider.list(indent: 36, endIndent: 8),
            FluxPressable(
              onTap: () => _selectTopic(topic),
              borderRadius: context.shapes.borderRadius(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    AppIcon(
                      topic.closed || topic.archived
                          ? AppIcons.topicClosed
                          : AppIcons.comment,
                      size: 18,
                      color: theme.colors.secondary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _topicTitle(context, topic.title),
                          _buildTopicMetaRow(context, topic, categories),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LocalEscapeGuard(
      canHandle: () => _hasLookup,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape &&
              _hasLookup) {
            _dismissResults();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: FluxAlertDialog(
          scrollable: true,
          title: Text(
            widget.editing ? l10n.link_editTitle : l10n.link_insertTitle,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FluxTextFormField(
                key: _urlKey,
                controller: _urlController,
                focusNode: _urlFocus,
                decoration: FluxInputDecoration(
                  floatingLabelBehavior: FluxLabelBehavior.inside,
                  labelText: l10n.link_urlOrTopic,
                  hintText: l10n.link_urlHint,
                  errorMaxLines: 3,
                  suffixIcon: _query.isEmpty
                      ? null
                      : FluxIconButton(
                          label: l10n.common_clear,
                          onPressed: () {
                            _urlController.clear();
                            _urlFocus.requestFocus();
                          },
                          icon: AppIcon(AppIcons.cancelCircle, size: 18),
                        ),
                ),
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                autofocus: true,
                textInputAction: widget.hideTextInput
                    ? TextInputAction.done
                    : TextInputAction.next,
                onFieldSubmitted: (_) {
                  if (widget.hideTextInput) {
                    _submit();
                  } else {
                    _textFocus.requestFocus();
                  }
                },
                validator: _validateUrl,
                autovalidateMode: AutovalidateMode.onUserInteractionIfError,
              ),
              if (_searching)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: FluxLinearProgress(),
                )
              else if (_searchFailed || _results != null)
                _suggestions(context),
              if (!widget.hideTextInput) ...[
                const SizedBox(height: 12),
                FluxTextFormField(
                  controller: _textController,
                  focusNode: _textFocus,
                  decoration: FluxInputDecoration(
                    floatingLabelBehavior: FluxLabelBehavior.inside,
                    labelText: l10n.link_textLabel,
                  ),
                  onChanged: (_) => _autoTitle = null,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                ),
              ],
            ],
          ),
          actions: [
            FluxDialogAction.cancel(
              child: FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.common_cancel),
              ),
            ),
            FluxButton(
              onPressed: _submit,
              child: Text(
                widget.editing
                    ? l10n.common_save
                    : widget.hideTextInput
                    ? l10n.common_confirm
                    : l10n.composer_toolsInsert,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 显示链接插入/编辑对话框
Future<Map<String, String>?> showLinkInsertDialog(
  BuildContext context, {
  String? initialText,
  String? initialUrl,
  bool editing = false,
  bool hideTextInput = false,
  Future<List<SearchTopic>> Function(String query)? searchTopics,
}) {
  return showAppDialog<Map<String, String>>(
    context: context,
    builder: (context) => LinkInsertDialog(
      initialText: initialText,
      initialUrl: initialUrl,
      editing: editing,
      hideTextInput: hideTextInput,
      searchTopics: searchTopics,
    ),
  );
}
