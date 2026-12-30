import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../../../services/fonts/font_catalog.dart';
import '../../../services/fonts/font_download_service.dart';
import '../../../theme/theme_spec.dart' show localizedName;
import '../../../utils/dialog_utils.dart';
import 'layers.dart';
import 'toolbar.dart';

Future<Color?> chooseMarkColor(BuildContext context, Color initial) {
  var color = HSVColor.fromColor(initial);
  return showAppDialog<Color>(
    context: context,
    builder: (dialog) {
      final s = dialog.l10n;
      return FluxAlertDialog(
        title: Text(s.imageEditor_color),
        scrollable: true,
        content: SizedBox(
          width: 344,
          child: StatefulBuilder(
            builder: (_, update) => FluxColorPicker(
              value: color,
              onChanged: (value) => update(() => color = value),
              hueLabel: s.imageEditor_hue,
              saturationLabel: s.imageEditor_saturation,
              brightnessLabel: s.imageEditor_luminance,
            ),
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(dialog),
            child: Text(s.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(dialog, color.toColor()),
            child: Text(s.common_confirm),
          ),
        ],
      );
    },
  );
}

/// 画笔和文字共用预设色。切换颜色保留当前不透明度。
class PhotoColors extends StatelessWidget {
  const PhotoColors({super.key, required this.color, required this.onChanged});
  final Color color;
  final ValueChanged<Color> onChanged;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final choices = {
      FluxSwatches.red: s.imageEditor_red,
      FluxSwatches.amber: s.imageEditor_yellow,
      FluxSwatches.green: s.imageEditor_green,
      FluxSwatches.blue: s.imageEditor_blue,
      FluxSwatches.white: s.imageEditor_white,
      FluxSwatches.black: s.imageEditor_black,
    };
    final opaque = color.withValues(alpha: 1).toARGB32();
    bool matches(Color swatch) => swatch.toARGB32() == opaque;
    return Row(
      children: [
        for (final e in choices.entries)
          Expanded(
            child: Semantics(
              selected: matches(e.key),
              child: FluxPressable(
                semanticLabel: e.value,
                onTap: () => onChanged(e.key.withValues(alpha: color.a)),
                child: SizedBox(
                  height: 44,
                  child: Center(
                    child: Container(
                      width: 28,
                      height: 28,
                      padding: const EdgeInsets.all(4),
                      decoration: ShapeDecoration(
                        shape: theme.shapes.circle(
                          side: matches(e.key)
                              ? BorderSide(
                                  color: theme.colors.foreground,
                                  width: 2,
                                )
                              : BorderSide.none,
                        ),
                      ),
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: e.key,
                          shape: theme.shapes.circle(
                            side: BorderSide(
                              color: theme.colors.secondary.withValues(
                                alpha: .5,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        FluxIconButton(
          label: s.imageEditor_customColor,
          icon: AppIcon(
            AppIcons.colorPicker,
            color: choices.keys.any(matches) ? theme.colors.secondary : color,
          ),
          onPressed: () async {
            final value = await chooseMarkColor(context, color);
            if (context.mounted && value != null) {
              onChanged(value.withValues(alpha: color.a));
            }
          },
        ),
      ],
    );
  }
}

enum _TextTab { keyboard, style, font }

class PhotoLabelEditor extends StatefulWidget {
  const PhotoLabelEditor({
    super.key,
    required this.size,
    required this.side,
    this.label,
    this.keyboardVisible = false,
    required this.onPreview,
    required this.onConfirm,
    required this.onCancel,
  });
  final Size size;
  final bool side;
  final PhotoLabel? label;
  final bool keyboardVisible;
  final ValueChanged<PhotoLabel?> onPreview;
  final VoidCallback onConfirm, onCancel;

  @override
  State<PhotoLabelEditor> createState() => _LabelEditorState();
}

class _LabelEditorState extends State<PhotoLabelEditor> {
  bool _sizing = false;
  final _focus = FocusNode();
  _TextTab _tab = _TextTab.keyboard;
  late bool _bold = widget.label?.bold ?? false;
  late bool _outline = widget.label?.outline ?? false;
  late bool _shadow = widget.label?.shadow ?? false;
  late String? _family = widget.label?.fontFamily;
  int _fontRequest = 0;
  late final _controller = TextEditingController(text: widget.label?.text);
  late var _align = widget.label?.align ?? TextAlign.center;
  late var _fill = widget.label?.fill ?? LabelFill.none;
  late var _color = widget.label?.color ?? FluxSwatches.white;
  late final _unit = widget.label?.fontSizeBasis ?? widget.size.shortestSide;
  late final _initial = ((widget.label?.fontSize ?? _unit * .07) / _unit).clamp(
    .01,
    .25,
  );
  late var _size = _initial;

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _update(VoidCallback change) {
    setState(change);
    final text = _controller.text.trim();
    final font = FluxTheme.of(context).text.body;
    final old = widget.label;
    if (text.isEmpty) {
      widget.onPreview(null);
      return;
    }
    if (old != null &&
        old.text == text &&
        old.color == _color &&
        old.align == _align &&
        old.fill == _fill &&
        old.bold == _bold &&
        old.shadow == _shadow &&
        old.outline == _outline &&
        old.fontFamily == (_family ?? font.fontFamily) &&
        _size == _initial) {
      widget.onPreview(old);
      return;
    }
    widget.onPreview(
      PhotoLabel(
        text: text,
        color: _color,
        fontSizeBasis: _unit,
        fontSize: _size == _initial && old != null
            ? old.fontSize
            : _unit * _size,
        maxWidth: old?.maxWidth ?? widget.size.width * .85,
        align: _align,
        fill: _fill,
        direction: Directionality.of(context),
        bold: _bold,
        outline: _outline,
        shadow: _shadow,
        fontFamily: _family ?? font.fontFamily,
        fontFamilyFallback: font.fontFamilyFallback,
      ),
    );
  }

  void _chooseFill(LabelFill fill) => _update(() {
    _fill = fill;
    if (fill == LabelFill.light && _color.computeLuminance() > .65) {
      _color = FluxSwatches.black;
    }
    if (fill == LabelFill.dark && _color.computeLuminance() < .1) {
      _color = FluxSwatches.white;
    }
  });

  void _switchTab(_TextTab tab) {
    if (tab == _TextTab.keyboard) {
      _focus.requestFocus();
    } else {
      _focus.unfocus();
    }
    setState(() => _tab = tab);
  }

  Widget _styles({required bool desktop}) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final options = [
      (s.imageEditor_bold, AppIcons.bold, _bold, () => _bold = !_bold),
      (
        s.imageEditor_outline,
        AppIcons.textSize,
        _outline,
        () => _outline = !_outline,
      ),
      (
        s.imageEditor_shadow,
        AppIcons.droplet,
        _shadow,
        () => _shadow = !_shadow,
      ),
      (
        s.imageEditor_left,
        AppIcons.alignLeft,
        _align == TextAlign.left,
        () => _align = TextAlign.left,
      ),
      (
        s.imageEditor_center,
        AppIcons.alignCenter,
        _align == TextAlign.center,
        () => _align = TextAlign.center,
      ),
      (
        s.imageEditor_right,
        AppIcons.alignRight,
        _align == TextAlign.right,
        () => _align = TextAlign.right,
      ),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        PhotoColors(
          color: _color,
          onChanged: (value) => _update(() => _color = value),
        ),
        if (desktop)
          PhotoValueSlider(
            label: s.imageEditor_opacity,
            value: _color.a,
            format: (v) => '${(v * 100).round()}%',
            onChanged: (alpha) =>
                _update(() => _color = _color.withValues(alpha: alpha)),
          )
        else
          Row(
            children: [
              Text(s.imageEditor_opacity, style: theme.text.detail),
              Expanded(
                child: FluxSlider(
                  semanticLabel: s.imageEditor_opacity,
                  value: _color.a,
                  divisions: 100,
                  onChanged: (alpha) =>
                      _update(() => _color = _color.withValues(alpha: alpha)),
                ),
              ),
              SizedBox(
                width: 48,
                child: Text(
                  '${(_color.a * 100).round()}%',
                  textAlign: TextAlign.end,
                  style: theme.text.detail,
                ),
              ),
            ],
          ),
        for (final group in [options.take(3), options.skip(3)])
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              spacing: 4,
              children: [
                for (final (name, icon, active, choose) in group)
                  Expanded(
                    child: desktop
                        ? Semantics(
                            selected: active,
                            child: FluxButton(
                              variant: active
                                  ? FluxButtonVariant.tonal
                                  : FluxButtonVariant.plain,
                              style: FluxButtonStyle.fixed(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                iconSize: 18,
                                foregroundColor: active
                                    ? FluxTheme.of(context).colors.selected
                                    : FluxTheme.of(context).colors.secondary,
                              ),
                              icon: AppIcon(icon),
                              onPressed: () => _update(choose),
                              child: Text(name),
                            ),
                          )
                        : PhotoOption(
                            title: name,
                            icon: AppIcon(icon),
                            active: active,
                            onTap: () => _update(choose),
                          ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _fonts() {
    final s = context.l10n;
    final service = FontDownloadService.instance;
    final theme = FluxTheme.of(context);
    final locale = Localizations.localeOf(context);
    final families = <String?, String>{
      null: s.imageEditor_defaultFont,
      'serif': s.imageEditor_serif,
      'monospace': s.imageEditor_monoFont,
      for (final entry in FontCatalog.all)
        entry.family: localizedName(entry.name, locale, entry.id),
    };
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) => GridView.extent(
        primary: false,
        maxCrossAxisExtent: 124,
        mainAxisExtent: 72,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        children: [
          for (final entry in families.entries)
            Builder(
              builder: (context) {
                final family = entry.key;
                final font = family == null
                    ? null
                    : FontCatalog.byFamily(family);
                final state = font == null ? null : service.stateOf(font);
                final busy =
                    state is FontQueued ||
                    state is FontVerifying ||
                    state is FontDownloading;
                final installed = font == null || state is FontInstalled;
                return PhotoOption(
                  title: entry.value,
                  active: family == _family,
                  onTap: busy
                      ? null
                      : () async {
                          final request = ++_fontRequest;
                          if (font != null) {
                            if (!installed) await service.install(font);
                            if (!mounted ||
                                request != _fontRequest ||
                                !await service.register(font)) {
                              return;
                            }
                          }
                          if (mounted && request == _fontRequest) {
                            _update(() => _family = family);
                          }
                        },
                  icon: busy
                      ? FluxCircularProgress(
                          size: 18,
                          value: state is FontDownloading
                              ? state.progress
                              : null,
                        )
                      : !installed
                      ? AppIcon(
                          state is FontFailed
                              ? AppIcons.reload
                              : AppIcons.download,
                        )
                      : Text(
                          s.reading_fontSample,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.body.copyWith(
                            fontFamily: family,
                            fontSize: 16,
                          ),
                        ),
                );
              },
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final desktop =
        widget.side && FluxAdaptive.of(context).platform.isDesktopPlatform;
    final styles = {
      LabelFill.none: s.imageEditor_textPlain,
      LabelFill.dark: s.imageEditor_textDark,
      LabelFill.light: s.imageEditor_textLight,
      LabelFill.ink: s.imageEditor_textTint,
    };
    // 输入从行首开始，样式面板的对齐只作用于画布上的段落。
    final field = FluxInputShell(
      color: theme.colors.panel,
      child: FluxTextField(
        controller: _controller,
        autofocus: true,
        focusNode: _focus,
        onTap: desktop ? null : () => _switchTab(_TextTab.keyboard),
        minLines: desktop ? 2 : 1,
        maxLines: desktop ? 4 : 2,
        keyboardType: TextInputType.multiline,
        onChanged: (_) => _update(() {}),
        decoration: FluxInputDecoration(
          hintText: s.imageEditor_inputText,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
          ),
        ),
      ),
    );
    final confirm = FluxButton(
      variant: desktop ? FluxButtonVariant.tonal : FluxButtonVariant.plain,
      onPressed: _controller.text.trim().isEmpty ? null : widget.onConfirm,
      child: Text(s.common_confirm),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (desktop) ...[
          field,
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            spacing: 6,
            children: [
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: widget.onCancel,
                child: Text(s.common_cancel),
              ),
              confirm,
            ],
          ),
          const SizedBox(height: 12),
          FluxSegmentedControl<_TextTab>(
            items: [
              FluxSegment(value: _TextTab.style, label: s.imageEditor_style),
              FluxSegment(value: _TextTab.font, label: s.imageEditor_font),
            ],
            selected: _tab == _TextTab.font ? _TextTab.font : _TextTab.style,
            onSelected: (tab) => setState(() => _tab = tab),
          ),
          const SizedBox(height: 8),
        ] else ...[
          Row(
            children: [
              FluxIconButton(
                label: s.common_cancel,
                icon: AppIcon(AppIcons.close),
                onPressed: widget.onCancel,
              ),
              Expanded(child: field),
              confirm,
            ],
          ),
          PhotoStrip(
            side: false,
            spacing: 16,
            children: [
              for (final entry in {
                _TextTab.keyboard: s.imageEditor_keyboard,
                _TextTab.style: s.imageEditor_style,
                _TextTab.font: s.imageEditor_font,
              }.entries)
                PhotoCategory(
                  entry.value,
                  _tab == entry.key,
                  () => _switchTab(entry.key),
                ),
            ],
          ),
        ],
        if (_tab == _TextTab.font)
          _fonts()
        else if (desktop || _tab == _TextTab.style) ...[
          if (desktop)
            PhotoValueSlider(
              label: s.imageEditor_fontSize,
              value: _size,
              min: .01,
              max: .25,
              divisions: 48,
              format: (v) => '${(v * 100).toStringAsFixed(1)}%',
              onChanged: (v) => _update(() => _size = v),
            ),
          _styles(desktop: desktop),
        ] else if (!widget.keyboardVisible)
          Row(
            children: [
              FluxIconButton(
                label: s.imageEditor_textAlign,
                icon: AppIcon(switch (_align) {
                  TextAlign.left => AppIcons.alignLeft,
                  TextAlign.right => AppIcons.alignRight,
                  _ => AppIcons.alignCenter,
                }),
                onPressed: () => _update(
                  () => _align = switch (_align) {
                    TextAlign.center => TextAlign.right,
                    TextAlign.right => TextAlign.left,
                    _ => TextAlign.center,
                  },
                ),
              ),
              Expanded(
                child: _sizing
                    ? PhotoRuler(
                        label: s.imageEditor_fontSize,
                        value: _size,
                        min: .01,
                        max: .25,
                        divisions: 48,
                        format: (v) => '${(v * 100).toStringAsFixed(1)}%',
                        onChanged: (v) => _update(() => _size = v),
                      )
                    : PhotoColors(
                        color: _color,
                        onChanged: (value) => _update(() => _color = value),
                      ),
              ),
              FluxIconButton(
                label: s.imageEditor_fontSize,
                selected: _sizing,
                icon: AppIcon(AppIcons.textSize),
                onPressed: () => setState(() => _sizing = !_sizing),
              ),
            ],
          ),
        if (desktop && _tab != _TextTab.font ||
            !desktop &&
                _tab == _TextTab.keyboard &&
                !widget.keyboardVisible) ...[
          if (desktop) const SizedBox(height: 8),
          PhotoStrip(
            side: widget.side,
            columns: 4,
            spacing: 2,
            children: [
              for (final e in styles.entries)
                PhotoOption(
                  title: e.value,
                  active: e.key == _fill,
                  onTap: () => _chooseFill(e.key),
                  icon: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      color: switch (e.key) {
                        LabelFill.none => null,
                        LabelFill.light => FluxSwatches.white,
                        LabelFill.dark => FluxSwatches.black,
                        LabelFill.ink => theme.colors.selected,
                      },
                      borderRadius: theme.shapes.borderRadius(5),
                    ),
                    child: Text(
                      s.reading_fontSample,
                      style: theme.text.body.copyWith(
                        fontWeight: FontWeight.w600,
                        color: switch (e.key) {
                          LabelFill.ink => theme.colors.onSelected,
                          LabelFill.none => theme.colors.foreground,
                          LabelFill.light => FluxSwatches.black,
                          LabelFill.dark => FluxSwatches.white,
                        },
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
