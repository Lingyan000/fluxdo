import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';
import 'image_editor/adjustments.dart';
import 'image_editor/canvas.dart';
import 'image_editor/document.dart';
import 'image_editor/emoji_dialog.dart';
import 'image_editor/label_dialog.dart';
import 'image_editor/layers.dart';
import 'image_editor/mark_options.dart';
import 'image_editor/privacy.dart';
import 'image_editor/privacy_options.dart';
import 'image_editor/renderer.dart';
import 'image_editor/signature.dart';
import 'image_editor/toolbar.dart';

export 'image_editor/renderer.dart' show PhotoOutput;

Future<Uint8List?> showAppImageEditor(
  BuildContext context, {
  required Uint8List bytes,
  VoidCallback? onMaskApplied,
  PhotoOutput outputFormat = PhotoOutput.png,
}) => Navigator.of(context).push<Uint8List>(
  InteractionPageRoute(
    builder: (editorContext) => AppImageEditor(
      bytes: bytes,
      outputFormat: outputFormat,
      onMaskApplied: onMaskApplied,
      onComplete: (bytes) {
        if (editorContext.mounted) Navigator.of(editorContext).pop(bytes);
      },
    ),
  ),
);

class AppImageEditor extends StatefulWidget {
  const AppImageEditor({
    super.key,
    required this.bytes,
    required this.onComplete,
    this.onMaskApplied,
    this.outputFormat = PhotoOutput.png,
  });

  final Uint8List bytes;
  final PhotoOutput outputFormat;
  final ValueChanged<Uint8List> onComplete;
  final VoidCallback? onMaskApplied;

  @override
  State<AppImageEditor> createState() => _AppImageEditorState();
}

class _AppImageEditorState extends State<AppImageEditor> {
  final _canvas = GlobalKey<PhotoCanvasState>();
  final _focus = FocusNode();
  PhotoLayer? _placement;
  final _pen = ValueNotifier<PenSettings>((
    color: FluxSwatches.red,
    width: 4,
    tool: MarkTool.free,
    fill: false,
    tips: ArrowTips.none,
  ));
  PhotoSource? _source;
  PhotoHistory? _history;
  PhotoPrivacy? _privacy;
  bool get _detecting =>
      _mode == PhotoTool.privacy &&
      _privacy?.mode == MaskMode.automatic &&
      (_privacy?.scanning ?? false);
  bool _failed = false;
  bool _saving = false;
  bool _closing = false;
  PhotoTool? _mode = PhotoTool.crop;
  PhotoCropTool _cropTool = PhotoCropTool.rotate;
  bool _adjusting = false;
  final _images = <ui.Image>[];
  bool _returnToMark = false;
  final _optionsKey = GlobalKey();
  PhotoDocument? _base;
  late Offset _anchor;
  int? _inputIndex;
  bool _comparing = false;
  double? _ratio;
  int? _selection;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pen.dispose();
    _focus.dispose();
    for (final image in _images) {
      image.dispose();
    }
    _privacy?.dispose();
    _history?.dispose();
    _source?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_failed) setState(() => _failed = false);
    try {
      final source = await PhotoSource.decode(widget.bytes);
      if (!mounted) {
        source.dispose();
        return;
      }
      setState(() {
        _source = source..addListener(_onTextureReady);
        _history = PhotoHistory(source.size)..addListener(_refresh);
      });
    } catch (error) {
      if (mounted) setState(() => _failed = true);
    }
  }

  // 拖动滑杆时会跳过历史刷新，但刚生成的打码纹理仍要替换画布和滤镜缩略图。
  void _onTextureReady() {
    if (mounted) setState(() {});
  }

  void _refresh() {
    final history = _history!;
    if (!mounted || (history.previewing && !_input)) return;
    setState(() {
      if (!history.modified) _comparing = false;
      final i = _selection;
      if (i != null && i >= history.current.layers.length) _selection = null;
      final ratio = _ratio;
      if (ratio != null &&
          (history.current.frame.crop.size.aspectRatio - ratio).abs() > .0001) {
        _ratio = null;
      }
    });
  }

  Future<void> _close() async {
    if (_saving || _closing) return;
    if (_picking) {
      _endInput(cancel: true);
      return;
    }
    if (_history?.modified ?? false) {
      _closing = true;
      final s = context.l10n;
      final discard = await showAppDialog<bool>(
        context: context,
        builder: (dialog) => FluxAlertDialog(
          title: Text(s.imageEditor_closeWarningTitle),
          content: Text(s.imageEditor_closeWarningMessage),
          actions: [
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(s.common_cancel),
            ),
            FluxButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(s.common_discard),
            ),
          ],
        ),
      );
      _closing = false;
      if (discard != true || !mounted) return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _done() async {
    final source = _source;
    if (_saving || source == null || _closing || _detecting) return;
    _endInput();
    final history = _history!..finish();
    if (!history.modified) return;
    setState(() => _saving = true);
    late final Uint8List bytes;
    try {
      bytes = await source.export(history.current, widget.outputFormat);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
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
      return;
    }
    if (!mounted) return;
    if (!history.current.masks.isEmpty) widget.onMaskApplied?.call();
    widget.onComplete(bytes);
  }

  void _undo({bool redo = false}) {
    final history = _history;
    if (history == null || _saving || _input) return;
    _canvas.currentState?.dismissDraft();
    setState(() {
      _selection = null;
      _inputIndex = null;
    });
    if (redo) {
      history.redo();
    } else {
      history.undo();
    }
  }

  void _select(int? i) {
    if (i == _selection) return;
    setState(() {
      _selection = i;
      if (_mode == PhotoTool.emoji) {
        _inputIndex = null;
      } else if (i != null && _mode != PhotoTool.paint) {
        _mode = null;
      }
    });
  }

  void _remove() {
    final i = _selection;
    if (i == null) return;
    _select(null);
    _history!.commit(_history!.current.remove(i));
  }

  void _duplicate() {
    final doc = _history!.current;
    final layer = doc.layers[_selection!];
    final frame = doc.frame;
    final center = frame.toFrame(layer.position);
    final shift = Offset(1, 1) * (frame.crop.shortestSide * .045);
    final target = frame.crop.contains(center + shift)
        ? center + shift
        : center - shift;
    _history!.commit(doc.add(layer.copyWith(position: frame.toSource(target))));
    _select(doc.layers.length);
  }

  void _flipLayer() {
    final index = _selection;
    if (index == null) return;
    final doc = _history!.current;
    final layer = doc.layers[index];
    _history!.commit(
      doc.replace(index, layer.copyWith(flipped: !layer.flipped)),
    );
  }

  bool get _input => _mode == PhotoTool.text;
  bool get _picking => _input || _mode == PhotoTool.emoji;

  Future<void> _sign() async {
    _canvas.currentState?.dismissDraft();
    final doc = _history!.current;
    final graphic = await writePhotoSignature(context, doc.frame.crop.size);
    if (!mounted || graphic == null) return;
    final center =
        _canvas.currentState?.insertionPoint ?? doc.frame.crop.center;
    _history!.commit(doc.add(PhotoLayer.place(doc.frame, graphic, center)));
    _select(doc.layers.length);
  }

  void _placeText() {
    _select(null);
    final size = _history!.current.frame.crop.size;
    final font = FluxTheme.of(context).text.body;
    _canvas.currentState?.placeText(
      PhotoLabel(
        text: context.l10n.imageEditor_inputText,
        color: FluxSwatches.white,
        fontFamily: font.fontFamily,
        fontFamilyFallback: font.fontFamilyFallback,
        shadow: true,
        fontSize: size.shortestSide * .07,
        maxWidth: size.width * .85,
      ),
    );
  }

  // 文字输入、字色和字号共用一次预览。确认时只写入一条历史。
  void _startInput(PhotoTool mode, {int? index, PhotoLayer? placement}) {
    _canvas.currentState?.dismissDraft();
    _placement = placement;
    final history = _history!..finish();
    final doc = history.current;
    setState(() {
      // 从局部裁框进入输入模式时，画布尚未切换到裁剪后的可见区域。
      _anchor = _mode == PhotoTool.crop && doc.frame.crop != doc.frame.bounds
          ? doc.frame.crop.center
          : _canvas.currentState?.insertionPoint ?? doc.frame.crop.center;
      if (!_picking) _returnToMark = _mode == PhotoTool.paint;
      _inputIndex = index;
      _mode = mode;
      _selection = null;
      _base = _input ? doc : null;
    });
    if (_input) history.begin();
  }

  PhotoLabel? get _existing {
    final index = _inputIndex;
    return index == null ? null : _base!.layers[index].graphic as PhotoLabel;
  }

  void _previewLabel(PhotoLabel? label) {
    final doc = _base!;
    final index = _inputIndex;
    final next = label == null || label == _existing
        ? doc
        : index == null
        ? doc.add(
            _placement?.copyWith(graphic: label) ??
                PhotoLayer.place(doc.frame, label, _anchor),
          )
        : doc.replace(index, doc.layers[index].copyWith(graphic: label));
    _history!.preview(next);
  }

  void _insertImage(ui.Image image, Offset? point) {
    _images.add(image);
    _placeSticker(
      PhotoSticker(image, _history!.current.frame.crop.size),
      point,
    );
  }

  void _insertEmoji(String text, Offset? point) {
    final size = _history!.current.frame.crop.size;
    final font = FluxTheme.of(context).text.body;
    _placeSticker(
      PhotoLabel(
        text: text,
        color: FluxSwatches.white,
        emoji: true,
        fontFamily: photoEmojiFonts.first,
        fontFamilyFallback: [
          ...photoEmojiFonts.skip(1),
          ...?font.fontFamilyFallback,
        ],
        fontSize: size.shortestSide * .2,
        maxWidth: size.width,
      ),
      point,
    );
  }

  void _placeSticker(Graphic graphic, Offset? point) {
    _focus.requestFocus();
    final history = _history!;
    final doc = history.current;
    final index = _inputIndex;
    if (point == null && index != null && index < doc.layers.length) {
      final layer = doc.layers[index];
      final old = layer.graphic;
      if (old is! PhotoLabel ||
          graphic is! PhotoLabel ||
          old.text != graphic.text) {
        final scale =
            layer.scale * old.bounds.longestSide / graphic.bounds.longestSide;
        history.commit(
          doc.replace(index, layer.copyWith(graphic: graphic, scale: scale)),
        );
      }
      _select(index);
    } else {
      final at =
          point ??
          _canvas.currentState?.stickerPosition(graphic.bounds.size) ??
          doc.frame.crop.center;
      history.commit(doc.add(PhotoLayer.place(doc.frame, graphic, at)));
      _select(doc.layers.length);
    }
  }

  void _endInput({bool cancel = false}) {
    if (!_picking) return;
    if (!_input) {
      setState(() {
        _mode = _returnToMark ? PhotoTool.paint : null;
        _selection ??= _inputIndex;
        _inputIndex = null;
      });
      return;
    }
    final history = _history!;
    history.finish(cancel: cancel);
    _focus.requestFocus();
    setState(() {
      _selection =
          _inputIndex ??
          (history.current.layers.length > _base!.layers.length
              ? _base!.layers.length
              : null);
      _mode = _returnToMark ? PhotoTool.paint : null;
      _inputIndex = null;
      _base = null;
      _placement = null;
    });
  }

  void _edit(int i) {
    final graphic = _history!.current.layers[i].graphic;
    if (graphic.canEdit) {
      _startInput(
        graphic.isSticker ? PhotoTool.emoji : PhotoTool.text,
        index: i,
      );
    }
  }

  void _choose(PhotoTool mode) {
    _canvas.currentState?.dismissDraft();
    _comparing = false;
    if (_picking) {
      final same = mode == _mode;
      if (same && FluxAdaptive.of(context).platform.isDesktopPlatform) {
        return;
      }
      _endInput();
      if (same) return;
    }
    _history!.finish();
    _privacy?.activate(false);
    if (mode == PhotoTool.text || mode == PhotoTool.emoji) {
      _startInput(mode);
      return;
    }
    setState(() {
      _selection = null;
      _mode = _mode == mode ? null : mode;
    });
    if (_mode == PhotoTool.privacy) {
      _privacy ??= PhotoPrivacy(
        _history!,
        _source!,
        ProviderScope.containerOf(context, listen: false),
      )..addListener(_refresh);
      _privacy!.activate(true);
    }
  }

  Widget _selectionBar(bool side) {
    final s = context.l10n;
    final i = _selection;
    final doc = _history!.current;
    return PhotoStrip(
      side: side,
      children: [
        if (i != null) ...[
          if (doc.layers[i].graphic.canEdit)
            FluxIconButton(
              label: s.common_edit,
              icon: AppIcon(AppIcons.edit),
              onPressed: () => _edit(i),
            ),
          FluxIconButton(
            label: s.imageEditor_duplicate,
            icon: AppIcon(AppIcons.copy),
            onPressed: _duplicate,
          ),
          FluxIconButton(
            label: s.common_delete,
            icon: AppIcon(AppIcons.trash),
            onPressed: _remove,
          ),
        ],
        FluxIconButton(
          label: s.imageViewer_zoomOut,
          icon: AppIcon(AppIcons.remove),
          onPressed: () => _canvas.currentState?.zoomBy(.8),
        ),
        FluxIconButton(
          label: s.imageEditor_fit,
          icon: AppIcon(AppIcons.fitWidth),
          onPressed: () => _canvas.currentState?.fit(),
        ),
        FluxIconButton(
          label: s.imageViewer_zoomIn,
          icon: AppIcon(AppIcons.add),
          onPressed: () => _canvas.currentState?.zoomBy(1.25),
        ),
      ],
    );
  }

  Graphic? get _selectedGraphic {
    final i = _selection;
    return i == null
        ? _canvas.currentState?.draftGraphic
        : _history!.current.layers[i].graphic;
  }

  Widget _options(bool side) => switch (_mode) {
    null => Center(child: _selectionBar(side)),
    PhotoTool.text => PhotoLabelEditor(
      side: side,
      keyboardVisible: MediaQuery.viewInsetsOf(context).bottom > 0,
      size: _base!.frame.crop.size,
      label: _existing,
      onPreview: _previewLabel,
      onConfirm: _endInput,
      onCancel: () => _endInput(cancel: true),
    ),
    PhotoTool.privacy => PhotoPrivacyOptions(privacy: _privacy!, side: side),
    PhotoTool.emoji => PhotoEmojiPicker(
      side: side,
      initialPacks:
          _inputIndex != null &&
          _history!.current.layers[_inputIndex!].graphic is PhotoSticker,
      onImage: _insertImage,
      onSelected: _insertEmoji,
      onCancel: () => _endInput(cancel: true),
    ),
    PhotoTool.paint => ValueListenableBuilder(
      valueListenable: _pen,
      builder: (_, pen, _) => MarkOptions(
        side: side,
        value: pen,
        selected: _selectedGraphic,
        actions: _selection != null
            ? _selectionBar(side)
            : FluxButton(
                variant: FluxButtonVariant.tonal,
                icon: AppIcon(AppIcons.edit),
                onPressed: _canvas.currentState?.editDraft,
                child: Text(context.l10n.imageEditor_inputText),
              ),
        onChanged: (p) {
          _canvas.currentState?.dismissDraft();
          _select(null);
          _pen.value = p;
        },
        onText: _placeText,
        onSticker: () => _startInput(PhotoTool.emoji),
        onSignature: _sign,
      ),
    ),
    final mode => PhotoAdjustments(
      history: _history!,
      cropTool: _cropTool,
      setCropTool: (tool) => setState(() => _cropTool = tool),
      dragging: _adjusting,
      setDragging: (active) {
        if (mounted && _adjusting != active) {
          setState(() => _adjusting = active);
        }
      },
      source: _source!.protectedFor(_history!.current.masks),
      mode: mode,
      side: side,
      ratio: _ratio,
      setRatio: (v) => setState(() => _ratio = v),
    ),
  };

  Widget _layout(BuildContext context, BoxConstraints box) {
    final adaptive = FluxAdaptive.of(context, viewport: box.biggest);
    final desktop = adaptive.platform.isDesktopPlatform;
    final precise = adaptive.input.pointer || desktop;
    final landscape = box.maxHeight < 380 && box.maxWidth > box.maxHeight;
    final width = landscape
        ? (box.maxWidth - 220).clamp(272.0, 316.0)
        : desktop
        ? (box.maxWidth * .28).clamp(324.0, 372.0)
        : precise
        ? 324.0
        : 348.0;
    final side = adaptive.canSplit(
      masterWidth: width,
      minDetailWidth: landscape
          ? 220
          : precise
          ? 380
          : 600,
    );
    final wrap = side && (!landscape || desktop);
    final reduced = isReducedMotionEnabled(context);
    final options = TweenAnimationBuilder<double>(
      key: ValueKey(_mode),
      tween: Tween(begin: reduced ? 1.0 : 0.0, end: 1.0),
      duration: reduced ? Duration.zero : FluxMotion.controlDuration,
      curve: FluxMotion.controlCurve,
      builder: (context, value, child) => Opacity(
        opacity: value.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, 10 * (1 - value)),
          child: child,
        ),
      ),
      child: KeyedSubtree(key: _optionsKey, child: _options(desktop || wrap)),
    );
    final controls = PhotoChrome(
      hidden: _adjusting,
      child: PhotoToolbar(
        side: wrap,
        selected: _mode == PhotoTool.emoji ? PhotoTool.paint : _mode,
        onSelected: _choose,
      ),
    );
    final maskPanel = desktop && _mode == PhotoTool.privacy;
    final canvas = Expanded(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(12, 8, 12, maskPanel ? 46 : 8),
            child: AbsorbPointer(
              absorbing: _input || _comparing,
              child: DragTarget<PhotoStickerDrag>(
                onWillAcceptWithDetails: (_) => _mode == PhotoTool.emoji,
                onAcceptWithDetails: (details) {
                  final point = _canvas.currentState?.stickerDropPoint(
                    details.offset,
                  );
                  if (point != null) details.data.place(point);
                },
                builder: (context, _, _) => ValueListenableBuilder(
                  valueListenable: _pen,
                  builder: (_, pen, _) => PhotoCanvas(
                    key: _canvas,
                    history: _history!,
                    source: _source!,
                    privacy: _mode == PhotoTool.privacy ? _privacy : null,
                    cropping: _mode == PhotoTool.crop,
                    freeTransform:
                        _mode == PhotoTool.crop &&
                        _cropTool == PhotoCropTool.free,
                    correcting: _adjusting,
                    cropRatio: _ratio,
                    compare: _comparing,
                    pen: _mode == PhotoTool.paint && _selection == null
                        ? pen
                        : null,
                    selection: _selection,
                    select: _select,
                    edit: _edit,
                    onDraftChanged: _refresh,
                    editDraft: (layer) =>
                        _startInput(PhotoTool.text, placement: layer),
                    duplicate: _duplicate,
                    remove: _remove,
                    flip: _flipLayer,
                  ),
                ),
              ),
            ),
          ),
          if (!_input &&
              !_adjusting &&
              _mode != PhotoTool.crop &&
              _history!.modified)
            if (maskPanel)
              Align(
                alignment: Alignment.bottomCenter,
                child: _compareButton(label: true),
              )
            else
              PositionedDirectional(
                end: 12,
                bottom: 8,
                child: _compareButton(),
              ),
        ],
      ),
    );
    if (side || desktop) {
      // 窗口缩窄后保留同一套键鼠控件。空间不足以固定入口时允许整个面板滚动。
      final height = side
          ? box.maxHeight
          : math.min(380.0, box.maxHeight * .52);
      final pinned =
          desktop && height >= MediaQuery.textScalerOf(context).scale(250);
      final panel = Padding(
        padding: EdgeInsets.symmetric(
          horizontal: landscape && !desktop ? 8 : 12,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: desktop || landscape ? 8 : 12),
            controls,
            if (desktop)
              const FluxDivider.group(height: 24, indent: 0, endIndent: 0)
            else
              SizedBox(height: landscape ? 8 : 20),
            if (pinned)
              Expanded(
                child: LayoutBuilder(
                  builder: (_, space) {
                    // 让网格直接接管侧栏滚动。小窗口仍要允许整组控件滚动。
                    if (_mode == PhotoTool.emoji && space.maxHeight >= 212) {
                      return options;
                    }
                    return SingleChildScrollView(
                      key: ValueKey(_mode),
                      primary: false,
                      padding: const EdgeInsets.only(bottom: 16),
                      child: options,
                    );
                  },
                ),
              )
            else ...[
              options,
              SizedBox(height: landscape ? 8 : 12),
            ],
          ],
        ),
      );
      final tools = pinned
          ? panel
          : SingleChildScrollView(primary: false, child: panel);
      if (!side) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            canvas,
            SizedBox(height: height, child: tools),
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          canvas,
          SizedBox(width: width, child: tools),
        ],
      );
    }
    // 为工具区预留相同高度。键盘挤压可用空间时优先保留当前输入与画布。
    final keyboard = MediaQuery.viewInsetsOf(this.context).bottom;
    final compact = _input && keyboard > 0;
    final extra = math.max(
      0.0,
      MediaQuery.textScalerOf(context).scale(14) - 14,
    );
    final height = math.min(
      _input
          ? math.max(112.0, 356 + extra * 4 - keyboard)
          : (_mode == PhotoTool.emoji ? 244 : 240) + extra * 4,
      box.maxHeight * (compact ? .64 : .56),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        canvas,
        AnimatedContainer(
          duration: reduced || compact
              ? Duration.zero
              : FluxMotion.controlDuration,
          curve: FluxMotion.controlCurve,
          height: height,
          child: Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: LayoutBuilder(
                    builder: (context, space) => SingleChildScrollView(
                      primary: false,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: space.maxHeight),
                        child: Center(child: options),
                      ),
                    ),
                  ),
                ),
              ),
              Offstage(
                offstage: _picking || height <= 95,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: controls,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _compareButton({bool label = false}) {
    final theme = FluxTheme.of(context);
    void compare(bool active) {
      if (mounted && _comparing != active) setState(() => _comparing = active);
    }

    return Semantics(
      button: true,
      label: context.l10n.imageEditor_compare,
      onTap: () => compare(!_comparing),
      toggled: _comparing,
      child: Listener(
        onPointerDown: (_) => compare(true),
        onPointerCancel: (_) => compare(false),
        onPointerUp: (_) => compare(false),
        child: label
            ? Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 16,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    AppIcon(
                      AppIcons.compare,
                      size: 18,
                      color: theme.colors.secondary,
                    ),
                    Text(
                      context.l10n.imageMask_compare,
                      style: theme.text.detail,
                    ),
                  ],
                ),
              )
            : Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  shape: theme.shapes.circle(),
                  color: theme.colors.panel.withValues(alpha: .8),
                ),
                child: AppIcon(
                  AppIcons.compare,
                  size: 22,
                  color: _comparing
                      ? theme.colors.selected
                      : theme.colors.secondary,
                ),
              ),
      ),
    );
  }

  FluxPageBar _topBar() {
    final s = context.l10n;
    final history = _history;
    final theme = FluxTheme.of(context);
    final target = theme.density.minTarget;
    const gap = 4.0;
    const inset = FluxBarActionGroup.inset;
    final enabled = !_detecting && (history?.modified ?? false);
    final leading = [
      if (!_saving) AppCloseButton(onPressed: _close),
      if (!_saving && history != null) ...[
        FluxIconButton(
          label: s.common_undo,
          icon: AppIcon(AppIcons.undo),
          onPressed: !_input && history.canUndo ? _undo : null,
        ),
        FluxIconButton(
          label: s.common_redo,
          icon: AppIcon(AppIcons.redo),
          onPressed: !_input && history.canRedo
              ? () => _undo(redo: true)
              : null,
        ),
      ],
    ];
    // 画布不会滚到顶栏背后，只保留操作按钮的边缘高光。
    return FluxPageBar(
      backgroundMode: FluxBarBackground.solid,
      backgroundColor: theme.colors.surface,
      scrolledUnderElevation: 0,
      highlightActions: true,
      toolbarBuilder: (_, bar) => PhotoChrome(hidden: _adjusting, child: bar),
      automaticallyImplyLeading: false,
      groupActions: false,
      leadingWidth: inset + (target + gap) * leading.length - gap,
      leading: leading.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsetsDirectional.only(start: inset),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: gap,
                children: [
                  for (final button in leading)
                    FluxBarActionGroup(child: button),
                ],
              ),
            ),
      actionsPadding: const EdgeInsetsDirectional.only(end: inset),
      actions: [
        if (_saving)
          FluxCircularProgress(
            size: 24,
            semanticLabel: s.imageEditor_applyingChanges,
          )
        else if (history != null) ...[
          FluxBarActionGroup(
            color: enabled ? theme.colors.accent : null,
            child: FluxButton(
              variant: FluxButtonVariant.plain,
              style: FluxButtonStyle.fixed(
                foregroundColor: theme.colors.onAccent,
                disabledForegroundColor: theme.colors.disabled,
              ),
              onPressed: enabled ? _done : null,
              child: Text(
                s.common_done,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(width: gap),
          FluxBarActionGroup(
            child: FluxMenuButton<VoidCallback>(
              tooltip: s.common_more,
              itemBuilder: (_) => [
                FluxMenuItem(
                  value: () => _canvas.currentState?.fit(),
                  child: Text(s.imageEditor_fit),
                ),
                FluxMenuItem(
                  value: () => _canvas.currentState?.zoomBy(1.25),
                  child: Text(s.imageViewer_zoomIn),
                ),
                FluxMenuItem(
                  value: () => _canvas.currentState?.zoomBy(.8),
                  child: Text(s.imageViewer_zoomOut),
                ),
                FluxMenuItem(
                  enabled: history.modified,
                  value: () {
                    _endInput(cancel: true);
                    _select(null);
                    _ratio = null;
                    history.commit(history.initial);
                    _canvas.currentState?.fit();
                  },
                  child: Text(s.imageEditor_resetAll),
                ),
              ],
              onSelected: (action) => action(),
              icon: AppIcon(AppIcons.moreVert),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final history = _history;
    final meta = FluxAdaptive.of(context).usesMetaKey;
    final surface = FluxTheme.of(context).colors.surface;
    return PopScope<Uint8List>(
      canPop: !_saving && !_picking && !(history?.modified ?? false),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close());
      },
      child: CallbackShortcuts(
        bindings: _saving
            ? const {}
            : {
                const SingleActivator(LogicalKeyboardKey.escape): _close,
                if (_input &&
                    FluxAdaptive.of(context).platform.isDesktopPlatform)
                  SingleActivator(
                    LogicalKeyboardKey.enter,
                    meta: meta,
                    control: !meta,
                  ): _endInput,
                if (history != null && !_input) ...{
                  SingleActivator(
                    LogicalKeyboardKey.keyZ,
                    meta: meta,
                    control: !meta,
                  ): _undo,
                  SingleActivator(
                    LogicalKeyboardKey.keyZ,
                    meta: meta,
                    control: !meta,
                    shift: true,
                  ): () =>
                      _undo(redo: true),
                  if (!meta)
                    const SingleActivator(
                      LogicalKeyboardKey.keyY,
                      control: true,
                    ): () =>
                        _undo(redo: true),
                  SingleActivator(
                    LogicalKeyboardKey.enter,
                    meta: meta,
                    control: !meta,
                  ): _done,
                  const SingleActivator(LogicalKeyboardKey.delete): _remove,
                  const SingleActivator(LogicalKeyboardKey.equal): () =>
                      _canvas.currentState?.zoomBy(1.25),
                  const SingleActivator(LogicalKeyboardKey.minus): () =>
                      _canvas.currentState?.zoomBy(.8),
                  const SingleActivator(LogicalKeyboardKey.digit0): () =>
                      _canvas.currentState?.fit(),
                },
              },
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          child: FluxScaffold(
            appBar: _topBar(),
            backgroundColor: surface,
            body: SafeArea(
              child: _failed
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(s.imageViewer_editFailed),
                          FluxButton(
                            onPressed: _load,
                            child: Text(s.common_retry),
                          ),
                        ],
                      ),
                    )
                  : history == null
                  ? Center(
                      child: FluxCircularProgress(
                        semanticLabel: s.imageEditor_initializingEditor,
                      ),
                    )
                  : AbsorbPointer(
                      absorbing: _saving,
                      child: LayoutBuilder(builder: _layout),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
