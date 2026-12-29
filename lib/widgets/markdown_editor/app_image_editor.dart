import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';
import 'image_editor/adjustments.dart';
import 'image_editor/canvas.dart';
import 'image_editor/document.dart';
import 'image_editor/emoji_dialog.dart';
import 'image_editor/label_dialog.dart';
import 'image_editor/layers.dart';
import 'image_editor/look.dart';
import 'image_editor/mark_options.dart';
import 'image_editor/renderer.dart';
import 'image_editor/toolbar.dart';

export 'image_editor/renderer.dart' show PhotoOutput;

Future<Uint8List?> showAppImageEditor(
  BuildContext context, {
  required Uint8List bytes,
  PhotoOutput outputFormat = PhotoOutput.png,
}) => Navigator.of(context).push<Uint8List>(
  InteractionPageRoute(
    builder: (editorContext) => AppImageEditor(
      bytes: bytes,
      outputFormat: outputFormat,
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
    this.outputFormat = PhotoOutput.png,
  });

  final Uint8List bytes;
  final PhotoOutput outputFormat;
  final ValueChanged<Uint8List> onComplete;

  @override
  State<AppImageEditor> createState() => _AppImageEditorState();
}

class _AppImageEditorState extends State<AppImageEditor> {
  final _canvas = GlobalKey<PhotoCanvasState>();
  final _pen = ValueNotifier<PenSettings>((
    color: FluxSwatches.red,
    width: 4,
    tool: MarkTool.free,
    fill: false,
    tips: ArrowTips.none,
  ));
  PhotoSource? _source;
  PhotoHistory? _history;
  bool _failed = false;
  bool _saving = false;
  bool _closing = false;
  PhotoTool _mode = PhotoTool.move;
  PhotoTune _tune = PhotoTune.brightness;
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
        _source = source;
        _history = PhotoHistory(source.size)..addListener(_refresh);
      });
    } catch (error) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _refresh() {
    final history = _history!;
    if (history.previewing || !mounted) return;
    setState(() {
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
    if (_saving || source == null || _closing) return;
    final history = _history!..finish();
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
    if (mounted) widget.onComplete(bytes);
  }

  void _undo({bool redo = false}) {
    final history = _history;
    if (history == null || _saving) return;
    setState(() => _selection = null);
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
      if (i != null) _mode = PhotoTool.move;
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

  Future<void> _label({required bool emoji, int? index}) async {
    final history = _history!..finish();
    final doc = history.current;
    final old = index == null ? null : doc.layers[index];
    final existing = old?.graphic as PhotoLabel?;
    final size = doc.frame.crop.size;
    PhotoLabel? label;
    if (emoji) {
      final value = await choosePhotoEmoji(context);
      if (value == null || !mounted) return;
      label = PhotoLabel(
        text: value,
        color: FluxSwatches.white,
        emoji: true,
        fontSize: existing?.fontSize ?? size.shortestSide * .2,
        maxWidth: existing?.maxWidth ?? size.width,
      );
    } else {
      label = await editPhotoLabel(context, size, existing);
    }
    if (!mounted || label == null || history.current != doc) return;
    if (old == null) {
      final center = _mode == PhotoTool.crop
          ? doc.frame.crop.center
          : _canvas.currentState?.insertionPoint ?? doc.frame.crop.center;
      history.commit(doc.add(PhotoLayer.place(doc.frame, label, center)));
    } else {
      history.commit(doc.replace(index!, old.copyWith(graphic: label)));
    }
    setState(() {
      _mode = PhotoTool.move;
      _selection = index ?? doc.layers.length;
    });
  }

  void _edit(int i) {
    final graphic = _history!.current.layers[i].graphic;
    if (graphic is PhotoLabel) {
      unawaited(_label(emoji: graphic.emoji, index: i));
    }
  }

  void _choose(PhotoTool mode) {
    _history!.finish();
    if (mode == PhotoTool.emoji || mode == PhotoTool.text) {
      unawaited(_label(emoji: mode == PhotoTool.emoji));
      return;
    }
    setState(() {
      _selection = null;
      _mode = mode;
    });
  }

  Widget _selectionBar(bool side) {
    final s = context.l10n;
    final i = _selection;
    final doc = _history!.current;
    return PhotoStrip(
      side: side,
      children: [
        if (i != null) ...[
          if (doc.layers[i].graphic is PhotoLabel)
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

  Widget _options(bool side) => switch (_mode) {
    PhotoTool.move || PhotoTool.text || PhotoTool.emoji => _selectionBar(side),
    PhotoTool.paint => ValueListenableBuilder(
      valueListenable: _pen,
      builder: (_, pen, _) =>
          MarkOptions(side: side, value: pen, onChanged: (p) => _pen.value = p),
    ),
    _ => PhotoAdjustments(
      history: _history!,
      source: _source!,
      mode: _mode,
      side: side,
      tune: _tune,
      setTune: (v) => setState(() => _tune = v),
      ratio: _ratio,
      setRatio: (v) => setState(() => _ratio = v),
    ),
  };

  Widget _layout(BuildContext context, BoxConstraints box) {
    final adaptive = FluxAdaptive.of(context, viewport: box.biggest);
    final theme = FluxTheme.of(context);
    final precise =
        adaptive.input.pointer || adaptive.platform.isDesktopPlatform;
    final landscape = box.maxHeight < 380 && box.maxWidth > box.maxHeight;
    final width = landscape
        ? 260.0
        : precise
        ? 300.0
        : 336.0;
    final side = adaptive.canSplit(
      masterWidth: width,
      minDetailWidth: landscape
          ? 240
          : precise
          ? 400
          : 600,
    );
    final controls = PhotoToolbar(
      side: side,
      selected: _mode,
      onSelected: _choose,
    );
    final canvas = Expanded(
      child: ColoredBox(
        color: theme.colorScheme.surfaceContainerLow,
        child: ValueListenableBuilder(
          valueListenable: _pen,
          builder: (_, pen, _) => PhotoCanvas(
            key: _canvas,
            history: _history!,
            source: _source!,
            cropping: _mode == PhotoTool.crop,
            cropRatio: _ratio,
            pen: _mode == PhotoTool.paint ? pen : null,
            selection: _selection,
            select: _select,
            edit: _edit,
          ),
        ),
      ),
    );
    final panel = SingleChildScrollView(
      primary: false,
      padding: EdgeInsets.all(side ? 12 : 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (side) ...[
            controls,
            const SizedBox(height: 16),
            const FluxDivider(),
            const SizedBox(height: 16),
          ],
          _options(side),
          if (!side) ...[const SizedBox(height: 6), controls],
        ],
      ),
    );
    if (side) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          canvas,
          SizedBox(width: width, child: panel),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        canvas,
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: box.maxHeight * .55),
          child: panel,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final history = _history;
    final meta = FluxAdaptive.of(context).usesMetaKey;
    final narrow = MediaQuery.sizeOf(context).width < 500;
    return PopScope<Uint8List>(
      canPop: !_saving && !(history?.modified ?? false),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close());
      },
      child: CallbackShortcuts(
        bindings: _saving
            ? const {}
            : {
                const SingleActivator(LogicalKeyboardKey.escape): _close,
                if (history != null) ...{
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
          autofocus: true,
          child: FluxScaffold(
            appBar: FluxPageBar(
              leading: _saving
                  ? const SizedBox.shrink()
                  : AppCloseButton(onPressed: _close),
              title: narrow
                  ? null
                  : Text(
                      s.imageUpload_editImage,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              actions: [
                if (history != null && !_saving) ...[
                  FluxIconButton(
                    label: s.common_undo,
                    icon: AppIcon(AppIcons.undo),
                    onPressed: history.canUndo ? _undo : null,
                  ),
                  FluxIconButton(
                    label: s.common_redo,
                    icon: AppIcon(AppIcons.redo),
                    onPressed: history.canRedo ? () => _undo(redo: true) : null,
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: FluxButton(
                      onPressed: _done,
                      child: Text(s.common_done),
                    ),
                  ),
                ],
                if (_saving)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: FluxCircularProgress(
                      size: 24,
                      semanticLabel: s.imageEditor_applyingChanges,
                    ),
                  ),
              ],
            ),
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
