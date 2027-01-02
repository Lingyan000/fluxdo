import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:emoji_extension/emoji_extension.dart' as unicode;
import 'package:file_picker/file_picker.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../l10n/s.dart';
import '../../../models/sticker.dart';
import '../../../services/blob_image_cache.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/image_tool_bytes.dart';
import '../sticker_picker.dart';
import '../picker_interaction.dart';
import '../picker_search_header.dart';
import '../sticker_preview.dart';
import 'layers.dart';

class PhotoStickerDrag {
  const PhotoStickerDrag(this.place);
  final ValueChanged<Offset> place;
}

enum _Source { emoji, packs }

/// 字符表情可离线使用，贴纸可从本机或已收藏、订阅的表情包取图。
class PhotoEmojiPicker extends StatefulWidget {
  const PhotoEmojiPicker({
    super.key,
    required this.side,
    required this.initialPacks,
    required this.onSelected,
    required this.onImage,
    required this.onCancel,
  });
  final bool side;
  final bool initialPacks;
  final void Function(String, Offset?) onSelected;
  final void Function(ui.Image, Offset?) onImage;
  final VoidCallback onCancel;

  @override
  State<PhotoEmojiPicker> createState() => _PhotoEmojiPickerState();
}

class _PhotoEmojiPickerState extends State<PhotoEmojiPicker> {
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
  late _Source _source = widget.initialPacks ? _Source.packs : _Source.emoji;
  final _search = TextEditingController();
  final _focus = FocusNode();
  bool _searching = false;
  bool _loading = false;
  unicode.Group? _group = unicode.Group.smileysAndEmotion;

  @override
  void initState() {
    super.initState();
    _search.addListener(_searchChanged);
    _readRecent();
  }

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _searchChanged() {
    final next = _search.text.toLowerCase().trim();
    if (next != _query) setState(() => _query = next);
  }

  void _closeSearch() {
    _focus.unfocus();
    _search.clear();
    setState(() => _searching = false);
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

  Future<void> _insertImage([StickerItem? item, Offset? point]) async {
    if (!mounted || _loading) return;
    setState(() => _loading = true);
    try {
      final Uint8List bytes;
      if (item == null) {
        final picked = await FilePicker.pickFiles(type: FileType.image);
        if (picked.isEmpty || !mounted) return;
        final path = picked.single.path;
        if (path == null) throw const FormatException('无法打开贴纸');
        bytes = await File(path).readAsBytes();
      } else {
        bytes = await BlobImageCache.fetch(
          BlobImageCache.stickerOriginalBucket,
          item.url,
        );
      }
      if (!mounted) return;
      final image = await ImageToolBytes.decodeFrame(bytes);
      if (mounted) {
        widget.onImage(image, point);
      } else {
        image.dispose();
      }
    } catch (_) {
      if (!mounted) return;
      await showAppDialog<void>(
        context: context,
        builder: (dialog) => FluxAlertDialog(
          content: Text(dialog.l10n.imageViewer_editFailed),
          actions: [
            FluxButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(dialog.l10n.common_ok),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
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

  void _insertEmoji(String emoji, [Offset? point]) {
    if (!mounted) return;
    unawaited(_remember(emoji));
    widget.onSelected(emoji, point);
  }

  Widget _symbol(String symbol, double size) => Text(
    symbol,
    textScaler: TextScaler.noScaling,
    style: TextStyle(
      fontFamily: photoEmojiFonts.first,
      fontFamilyFallback: photoEmojiFonts.sublist(1),
      fontSize: size,
      height: 1.2,
    ),
  );

  Widget _draggable(
    Widget child,
    Widget feedback,
    ValueChanged<Offset> place,
  ) => Draggable<PhotoStickerDrag>(
    data: PhotoStickerDrag(place),
    dragAnchorStrategy: pointerDragAnchorStrategy,
    maxSimultaneousDrags: 1,
    feedback: FractionalTranslation(
      translation: const Offset(-.5, -.5),
      child: SizedBox.square(dimension: 68, child: Center(child: feedback)),
    ),
    child: child,
  );

  Widget _categoriesBar(BuildContext context, bool desktop) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final groups = <unicode.Group?, (String, String)>{
      if (_recent.isNotEmpty) null: (s.common_recentlyUsed, ''),
      unicode.Group.smileysAndEmotion: (s.imageEditor_emojiSmileys, '🙂'),
      unicode.Group.animalsAndNature: (s.imageEditor_emojiAnimals, '🐻'),
      unicode.Group.foodAndDrink: (s.imageEditor_emojiFood, '🍔'),
      unicode.Group.travelAndPlaces: (s.imageEditor_emojiTravel, '🚗'),
      unicode.Group.activities: (s.imageEditor_emojiActivities, '⚽'),
      unicode.Group.objects: (s.imageEditor_emojiObjects, '💡'),
      unicode.Group.symbols: (s.imageEditor_emojiSymbols, '❤️'),
      unicode.Group.flags: (s.imageEditor_emojiFlags, '🚩'),
    };
    if (_searching) {
      return PickerSearchInlineHeader(
        controller: _search,
        focusNode: _focus,
        hintText: s.emoji_searchHint,
        showClear: _query.isNotEmpty,
        onClose: _closeSearch,
      );
    }
    return Row(
      children: [
        FluxIconButton(
          label: s.emoji_searchTooltip,
          icon: AppIcon(AppIcons.magnifier, size: 20),
          onPressed: () => setState(() => _searching = true),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (_, box) {
              final slot = (box.maxWidth / groups.length).clamp(
                desktop ? 24.0 : 36.0,
                48.0,
              );
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                primary: false,
                child: Row(
                  children: [
                    for (final e in groups.entries)
                      FluxTooltip(
                        message: e.value.$1,
                        child: PickerTabButton(
                          label: e.value.$1,
                          selected: _group == e.key,
                          onTap: () => setState(() => _group = e.key),
                          child: SizedBox(
                            width: slot,
                            height: 40,
                            child: Center(
                              child: DecoratedBox(
                                decoration: ShapeDecoration(
                                  color: _group == e.key
                                      ? theme.colors.panelHigh
                                      : FluxSwatches.transparent,
                                  shape: theme.shapes.circle(),
                                ),
                                child: SizedBox.square(
                                  dimension: 32,
                                  child: Center(
                                    child: e.key == null
                                        ? AppIcon(
                                            AppIcons.clock,
                                            size: 18,
                                            color: theme.colors.secondary,
                                          )
                                        : _symbol(e.value.$2, 18),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _emojis(BuildContext context, bool desktop) {
    final results = _results;
    if (results.isEmpty) {
      return AppEmptyState.compact(
        icon: _query.isEmpty ? AppIcons.smile : AppIcons.searchEmpty,
        title: _query.isEmpty
            ? context.l10n.common_noContent
            : context.l10n.emoji_searchNotFound,
        animate: false,
      );
    }
    return GridView.builder(
      key: PageStorageKey((_group, _query)),
      primary: false,
      padding: const EdgeInsets.symmetric(vertical: 4),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 48,
        mainAxisExtent: 44,
      ),
      itemCount: results.length,
      itemBuilder: (context, index) {
        final emoji = results[index];
        final cell = FluxPressable(
          semanticLabel: emoji.name,
          onTap: () => _insertEmoji(emoji.value),
          child: Center(child: _symbol(emoji.value, 27)),
        );
        if (!desktop) return cell;
        return _draggable(
          cell,
          _symbol(emoji.value, 52),
          (point) => _insertEmoji(emoji.value, point),
        );
      },
    );
  }

  Widget _packs(bool desktop) {
    final picker = StickerPicker.images(
      onImageSelected: _insertImage,
      inlineSearch: desktop,
    );
    if (!desktop) return picker;
    return StickerDragScope(
      wrap: (item, child) => _draggable(
        child,
        StickerThumbnail(sticker: item),
        (point) => _insertImage(item, point),
      ),
      child: picker,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final desktop = FluxAdaptive.of(context).platform.isDesktopPlatform;
    final emoji = _source == _Source.emoji;
    return LayoutBuilder(
      builder: (context, box) {
        final compact =
            box.maxWidth < MediaQuery.textScalerOf(context).scale(290);
        return SizedBox(
          height: box.hasBoundedHeight
              ? box.maxHeight
              : widget.side
              ? 320
              : 238 + MediaQuery.textScalerOf(context).scale(14) - 14,
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: FluxSegmentedControl<_Source>(
                      items: [
                        FluxSegment(
                          value: _Source.emoji,
                          label: s.imageEditor_emoji,
                        ),
                        FluxSegment(value: _Source.packs, label: s.sticker_tab),
                      ],
                      selected: _source,
                      onSelected: (value) {
                        if (_source == value) return;
                        _closeSearch();
                        setState(() => _source = value);
                      },
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (_loading)
                    const SizedBox.square(
                      dimension: 44,
                      child: Center(child: FluxCircularProgress(size: 20)),
                    )
                  else if (compact)
                    FluxIconButton(
                      label: s.common_import,
                      icon: AppIcon(AppIcons.gallery),
                      onPressed: _insertImage,
                    )
                  else
                    FluxButton(
                      variant: FluxButtonVariant.plain,
                      icon: AppIcon(AppIcons.gallery, size: 18),
                      onPressed: _insertImage,
                      child: Text(s.common_import),
                    ),
                  FluxIconButton(
                    icon: AppIcon(AppIcons.close),
                    label: s.common_close,
                    onPressed: widget.onCancel,
                  ),
                ],
              ),
              if (emoji) ...[
                const SizedBox(height: 4),
                _categoriesBar(context, desktop),
              ],
              const FluxDivider.group(height: 8, indent: 0, endIndent: 0),
              Expanded(
                child: emoji ? _emojis(context, desktop) : _packs(desktop),
              ),
            ],
          ),
        );
      },
    );
  }
}
