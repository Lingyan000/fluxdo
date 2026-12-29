import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/semantic_editor.dart' show isSafeSemanticUrl;

import '../../../../../l10n/s.dart';
import '../../models/category.dart';
import '../../models/search_result.dart';
import '../../providers/category_provider.dart';
import '../../services/discourse/discourse_service.dart';
import '../../utils/color_utils.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/url_helper.dart';
import '../common/emoji_text.dart';

/// 链接插入/编辑对话框(官方 upsert-hyperlink 对齐):
/// - URL 框输入非 http 文字(≥4 字符)→ 站内话题搜索联想,选中回填
///   URL + 标题(引用站内帖高频);
/// - 提交时 URL 规范化:无协议补 https://, 编码散落 `%` 与空格/非 ASCII 字符;
/// - 校验链接协议安全性，拦截 `javascript:`/`vbscript:`/`data:` 等危险协议;
/// - [editing] = 编辑既有链接(标题/按钮文案切换);
/// - [hideTextInput] = 非空选区套链时隐藏文本框，保护选区内已有富格式。
/// 返回 {text: '链接文本', url: 'https://...'};text 可空(调用方
/// 兜底用 url 当显示文字 —— 官方同语义)。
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
    if (trimmed.isEmpty || _controlCharsRe.hasMatch(trimmed)) return false;
    final normalized = normalizeUrl(trimmed);
    if (!isSafeSemanticUrl(normalized, requireValidUri: true)) return false;
    final uri = Uri.tryParse(normalized);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'http' || scheme == 'https') {
      return uri.host.isNotEmpty;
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
  final _formKey = GlobalKey<FormState>();

  Timer? _searchDebounce;
  List<SearchTopic> _results = const [];
  bool _searching = false;
  int _searchSeq = 0;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.initialText);
    _urlController = TextEditingController(text: widget.initialUrl);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _textController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  static String normalizeUrl(String url) => LinkInsertDialog.normalizeUrl(url);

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

  void _dismissResults() {
    _searchDebounce?.cancel();
    _searchSeq++;
    if (_results.isNotEmpty || _searching) {
      setState(() {
        _results = const [];
        _searching = false;
      });
    }
  }

  void _onUrlChanged(String value) {
    _searchDebounce?.cancel();
    final q = value.trim();
    // 官方口径:<4 字符或 http 开头不搜(已是 URL)
    if (q.length < 4 || q.startsWith('http')) {
      if (_results.isNotEmpty || _searching) {
        setState(() {
          _results = const [];
          _searching = false;
        });
      }
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 400), () async {
      final seq = ++_searchSeq;
      if (!mounted) return;
      setState(() => _searching = true);
      List<SearchTopic> topics = const [];
      try {
        if (widget.searchTopics != null) {
          topics = await widget.searchTopics!(q);
        } else {
          final result = await DiscourseService().search(
            query: q,
            typeFilter: 'topic',
          );
          // 话题信息挂在 posts[].topic 上,按话题去重
          final seen = <int>{};
          topics = [
            for (final p in result.posts)
              if (p.topic != null && seen.add(p.topic!.id)) p.topic!,
          ];
        }
      } catch (_) {
        // 搜索失败静默(纯联想,不挡手动输入)
      }
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searching = false;
        _results = topics.take(6).toList();
      });
    });
  }

  void _selectTopic(SearchTopic t) {
    _searchDebounce?.cancel();
    _searchSeq++; // 作废在途搜索
    _urlController.text = UrlHelper.resolveUrl('/t/${t.slug}/${t.id}');
    if (!widget.hideTextInput && _textController.text.trim().isEmpty) {
      _textController.text = t.title;
    }
    setState(() {
      _results = const [];
      _searching = false;
    });
  }

  void _submit() {
    if (_formKey.currentState!.validate()) {
      Navigator.of(context).pop({
        'text': _textController.text,
        'url': normalizeUrl(_urlController.text),
      });
    }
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

  @override
  Widget build(BuildContext context) {
    final scheme = FluxTheme.of(context).colorScheme;
    final categoryMap = _results.isEmpty
        ? const <int, Category>{}
        : _readCategoryMap(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            _results.isNotEmpty) {
          _dismissResults();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: FluxAlertDialog(
        title: Text(widget.editing ? '编辑链接' : S.current.link_insertTitle),
        content: Form(
          key: _formKey,
          child: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FluxTextFormField(
                  controller: _urlController,
                  decoration: FluxInputDecoration(
                    labelText: 'URL / 搜索站内话题',
                    hintText: 'https://… 或输入关键词搜话题',
                    suffixIcon: _searching
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: FluxCircularProgress(size: 36, strokeWidth: 2),
                            ),
                          )
                        : null,
                  ),
                  keyboardType: TextInputType.url,
                  autofocus: true,
                  textInputAction: widget.hideTextInput
                      ? TextInputAction.done
                      : TextInputAction.next,
                  onChanged: _onUrlChanged,
                  onFieldSubmitted: widget.hideTextInput
                      ? (_) => _submit()
                      : null,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return S.current.link_urlRequired;
                    }
                    if (!LinkInsertDialog.isValidUrl(value)) {
                      return S.current.editor_invalidLinkUrl;
                    }
                    return null;
                  },
                ),
                // 站内话题联想(官方 internal-link-results 同位)
                if (_results.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 6),
                    constraints: const BoxConstraints(maxHeight: 210),
                    decoration: ShapeDecoration(
                      color: scheme.surfaceContainerLow,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(8),
                        side: BorderSide(
                          color: scheme.outlineVariant.withValues(alpha: 0.5),
                        ),
                      ),
                    ),
                    child: ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: _results.length,
                      itemBuilder: (c, i) {
                        final t = _results[i];
                        return FluxPressable(
                          onTap: () => _selectTopic(t),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    if (t.closed || t.archived) ...[
                                      AppIcon(
                                        AppIcons.topicClosed,
                                        size: 13,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: 4),
                                    ],
                                    Expanded(
                                      child: EmojiText(
                                        t.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                    ),
                                  ],
                                ),
                                _buildTopicMetaRow(c, t, categoryMap),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                if (!widget.hideTextInput) ...[
                  const SizedBox(height: 16),
                  FluxTextFormField(
                    controller: _textController,
                    decoration: FluxInputDecoration(
                      labelText: S.current.link_textLabel,
                      hintText: '可空,默认用 URL',
                    ),
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _submit(),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.of(context).pop(),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: _submit,
            child: Text(widget.editing ? '保存' : S.current.common_confirm),
          ),
        ],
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
