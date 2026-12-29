import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:emoji_extension/emoji_extension.dart' as unicode;
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../l10n/s.dart';
import '../../../utils/dialog_utils.dart';

/// 图片标注直接绘制字符，不依赖论坛图片服务或网络。
Future<String?> choosePhotoEmoji(BuildContext context) => showAppDialog<String>(
  context: context,
  builder: (_) => const _EmojiDialog(),
);

class _EmojiDialog extends StatefulWidget {
  const _EmojiDialog();
  @override
  State<_EmojiDialog> createState() => _EmojiDialogState();
}

class _EmojiDialogState extends State<_EmojiDialog> {
  static const _key = 'image_editor_recent_emoji';
  static final _bySymbol = {
    for (final e in unicode.Emojis.all)
      if (e.status == unicode.Status.fullyQualified &&
          e.group != unicode.Group.component)
        e.value: e,
  };
  static final _categories = _grouped();
  static Map<unicode.Group, List<unicode.Emoji>> _grouped() {
    final groups = <unicode.Group, List<unicode.Emoji>>{};
    for (final emoji in _bySymbol.values) {
      final group = emoji.group == unicode.Group.peopleAndBody
          ? unicode.Group.smileysAndEmotion
          : emoji.group;
      (groups[group] ??= []).add(emoji);
    }
    return groups;
  }

  List<unicode.Emoji> _recent = const [];
  String _query = '';
  unicode.Group? _group = unicode.Group.smileysAndEmotion;

  @override
  void initState() {
    super.initState();
    _readRecent();
  }

  Future<void> _readRecent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final last = prefs.getStringList(_key) ?? const [];
      setState(() => _recent = [for (final symbol in last) ?_bySymbol[symbol]]);
    } catch (_) {
      // 不可用时仍允许离线选择。
    }
  }

  Future<void> _remember(String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final symbols = {value, ...?prefs.getStringList(_key)};
      await prefs.setStringList(_key, symbols.take(32).toList());
    } catch (_) {
      // 保存历史失败不影响本次插入。
    }
  }

  List<unicode.Emoji> get _results {
    if (_query.isEmpty) return _categories[_group] ?? _recent;
    return _bySymbol.values
        .where(
          (e) =>
              e.value.contains(_query) ||
              e.name.toLowerCase().contains(_query) ||
              e.alsoKnownAs.any((name) => name.toLowerCase().contains(_query)),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final results = _results;
    final categories = <unicode.Group?, String>{
      if (_recent.isNotEmpty) null: s.common_recentlyUsed,
      unicode.Group.smileysAndEmotion: s.imageEditor_emojiSmileys,
      unicode.Group.animalsAndNature: s.imageEditor_emojiAnimals,
      unicode.Group.foodAndDrink: s.imageEditor_emojiFood,
      unicode.Group.travelAndPlaces: s.imageEditor_emojiTravel,
      unicode.Group.activities: s.imageEditor_emojiActivities,
      unicode.Group.objects: s.imageEditor_emojiObjects,
      unicode.Group.symbols: s.imageEditor_emojiSymbols,
      unicode.Group.flags: s.imageEditor_emojiFlags,
    };
    return FluxDialog(
      child: SizedBox(
        width: 460,
        height: 460,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: LayoutBuilder(
            builder: (context, box) {
              final compact = box.maxHeight < 160;
              return Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: FluxTextField(
                          decoration: FluxInputDecoration(
                            hintText: s.common_searchHint,
                          ),
                          onChanged: (text) => setState(
                            () => _query = text.trim().toLowerCase(),
                          ),
                        ),
                      ),
                      FluxIconButton(
                        icon: AppIcon(AppIcons.close),
                        label: s.common_close,
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                  if (!compact && _query.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: FluxButtonGroup<unicode.Group?>.connected(
                        items: [
                          for (final e in categories.entries)
                            FluxButtonGroupItem(
                              value: e.key,
                              label: Text(e.value),
                            ),
                        ],
                        selected: _group,
                        scrollable: true,
                        onSelected: (g) => setState(() => _group = g),
                      ),
                    ),
                  Expanded(
                    child: results.isEmpty
                        ? Center(child: Text(s.common_noContent))
                        : GridView.builder(
                            key: ValueKey((_group, _query)),
                            primary: false,
                            padding: const EdgeInsets.only(top: 8),
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 56,
                                ),
                            itemCount: results.length,
                            itemBuilder: (context, index) {
                              final emoji = results[index];
                              return FluxIconButton(
                                label: emoji.name,
                                icon: Text(
                                  emoji.value,
                                  style: const TextStyle(fontSize: 25),
                                ),
                                onPressed: () {
                                  unawaited(_remember(emoji.value));
                                  Navigator.pop(context, emoji.value);
                                },
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
