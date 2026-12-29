import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:fluxdo_render/fluxdo_render.dart';

import '../../l10n/s.dart';
import '../../services/highlighter_service.dart';
import '../../theme/app_colors.dart';
import 'virtualized_code_view.dart';

/// 代码卡片工具栏纯图标复制按钮（无固定文字标签，接光学模糊微过渡）。
class CodeBlockCopyButton extends StatefulWidget {
  const CodeBlockCopyButton({
    super.key,
    required this.code,
    this.iconSize = 15,
  });

  final String code;
  final double iconSize;

  @override
  State<CodeBlockCopyButton> createState() => _CodeBlockCopyButtonState();
}

class _CodeBlockCopyButtonState extends State<CodeBlockCopyButton> {
  bool _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = FluxTheme.of(context).colorScheme;
    final selectedColor = context.emphasis.selected;
    final tooltip = _copied
        ? context.l10n.codeBlock_copied
        : context.l10n.common_copy;
    return _CodeHeaderIconButton(
      tooltip: tooltip,
      active: _copied,
      onTap: _copy,
      child: BlurReplaceSwitcher(
        preset: BlurTransitionPreset.micro,
        child: AppIcon(
          _copied ? AppIcons.check : AppIcons.copy,
          key: ValueKey(_copied),
          size: widget.iconSize,
          color: _copied ? selectedColor : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 代码卡片顶栏紧凑图标按钮（固定 28×28 热区、统一圆角与激活态底色）。
class _CodeHeaderIconButton extends StatelessWidget {
  const _CodeHeaderIconButton({
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.active = false,
  });

  final String tooltip;
  final VoidCallback onTap;
  final Widget child;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final selectedColor = context.emphasis.selected;
    final radius = context.shapes.borderRadius(6);
    return FluxTooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: FluxSurface(
        color: active
            ? selectedColor.withValues(alpha: 0.12)
            : FluxSwatches.transparent,
        shape: RoundedSuperellipseBorder(borderRadius: radius),
        clipBehavior: Clip.antiAlias,
        child: FluxPressable(
          onTap: onTap,
          shape: RoundedSuperellipseBorder(borderRadius: radius),
          child: SizedBox(
            width: 28,
            height: 28,
            child: Center(child: child),
          ),
        ),
      ),
    );
  }
}

/// 主项目自定义代码块卡片外壳（保留 [FluxdoRender] 字符级选区）。
///
/// 相比子包默认外壳的升级：
/// - 统一使用主题 `AppColors.codeBackground`（叠加 `PageBackgroundScope`），
///   让对比度校验后的语法高亮色真正落在匹配底色上；
/// - 顶栏采用轻微层级底色：左侧展示语言名（`auto` 探测完成后经光学模糊微过渡
///   平滑回填真实语言名）与行数提示，右侧提供纯图标工具组（自动换行 / 展开收起 /
///   复制），状态切换统一走 `BlurReplaceSwitcher(preset: BlurTransitionPreset.micro)`；
/// - 行号与代码正文统一使用 `fontSize: 13, height: 1.5`，消除长代码错行漂移；
/// - 超过限高（400px）时底部叠柔和渐隐遮罩与「展开全部」轻胶囊，支持原位平滑展开。
class CodeBlockCard extends StatefulWidget {
  const CodeBlockCard({
    super.key,
    required this.node,
    required this.wrapSelectable,
  });

  final CodeBlockNode node;
  final CodeBlockSelectableWrapper wrapSelectable;

  @override
  State<CodeBlockCard> createState() => _CodeBlockCardState();
}

class _CodeBlockCardState extends State<CodeBlockCard> {
  static const double _kFontSize = 13.0;
  static const double _kLineHeight = 1.5;
  static const double _kCodePadding = 12.0;
  static const double _kVerticalPadding = _kCodePadding * 2;
  static const double _kCollapsedMaxHeight = 400.0;

  /// 行数不超过该阈值时展开/收起启用平滑高度动画；超长代码直接切态，避免外层列表连续重排。
  static const int _kAnimatedExpandMaxLines = 120;

  static final _view = RenderStateSlot<({bool wrap, bool expanded})>();
  static final _vertical = RenderStateSlot<double>();
  static final _horizontal = RenderStateSlot<double>();
  late final ScrollController _vController;
  late final ScrollController _hController;
  final _viewportKey = GlobalKey();

  HighlightResult? _result;
  TextSpan? _cachedWrappedSpan;
  Map<String, TextStyle>? _cachedSyntax;
  Color? _cachedBaseColor;

  Float64List? _cachedWrapLineTops;
  double? _cachedWrapWidth;
  double? _cachedWrapLineHeight;
  TextScaler? _cachedWrapTextScaler;

  bool _wrap = false;
  bool _expanded = false;
  bool _atBottom = false;

  late CodeLineIndex _lineIndex;
  late double _lineNumberWidth;

  @override
  void initState() {
    super.initState();
    final id = widget.node.id;
    final view = _view.read(context, id);
    _wrap = view?.wrap ?? false;
    _expanded = view?.expanded ?? false;
    _vController = _vertical.controller(context, id);
    _hController = _horizontal.controller(context, id);
    _recomputeMetrics();
    _vController.addListener(_onVerticalScroll);
    if (_vController.initialScrollOffset > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onVerticalScroll();
      });
    }
    _initOrLoadHighlight();
  }

  void _setView({bool? expanded, bool? wrap}) {
    setState(() {
      _wrap = wrap ?? _wrap;
      _expanded = expanded ?? _expanded;
      if (expanded == false) _atBottom = false;
      _view.write(context, widget.node.id, (wrap: _wrap, expanded: _expanded));
    });
  }

  @override
  void didUpdateWidget(CodeBlockCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.node.code != widget.node.code ||
        oldWidget.node.language != widget.node.language) {
      _recomputeMetrics();
      _cachedWrappedSpan = null;
      _cachedWrapLineTops = null;
      _expanded = false;
      _atBottom = false;
      _initOrLoadHighlight();
    }
  }

  @override
  void dispose() {
    _vController.removeListener(_onVerticalScroll);
    _vController.dispose();
    _hController.dispose();
    super.dispose();
  }

  void _recomputeMetrics() {
    _lineIndex = CodeLineIndex.build(widget.node.code);
    final padWidth = _lineIndex.lineCount.toString().length;
    _lineNumberWidth = padWidth * 8.5 + 22;
  }

  void _onVerticalScroll() {
    final positions = _vController.positions;
    if (positions.isEmpty) return;
    final pos = positions.last;
    if (!pos.hasPixels || !pos.hasContentDimensions) return;
    final nearBottom =
        pos.maxScrollExtent <= 0 || pos.pixels >= pos.maxScrollExtent - 8;
    if (nearBottom != _atBottom) {
      setState(() => _atBottom = nearBottom);
    }
  }

  Float64List _obtainWrapLineTops({
    required double wrapWidth,
    required double lineHeight,
    required double charWidth,
    required TextStyle baseStyle,
    required TextScaler textScaler,
  }) {
    final quantizedWidth = wrapWidth.floorToDouble();
    if (_cachedWrapLineTops != null &&
        _cachedWrapWidth == quantizedWidth &&
        _cachedWrapLineHeight == lineHeight &&
        _cachedWrapTextScaler == textScaler) {
      return _cachedWrapLineTops!;
    }
    final tops = _lineIndex.computeWrapLineTops(
      widget.node.code,
      wrapWidth: quantizedWidth,
      lineHeight: lineHeight,
      charWidth: charWidth,
      baseStyle: baseStyle,
      textScaler: textScaler,
    );
    _cachedWrapLineTops = tops;
    _cachedWrapWidth = quantizedWidth;
    _cachedWrapLineHeight = lineHeight;
    _cachedWrapTextScaler = textScaler;
    return tops;
  }

  void _initOrLoadHighlight() {
    final cached = HighlighterService.instance.getCachedResult(
      widget.node.code,
      language: widget.node.language,
    );
    if (cached != null) {
      _result = cached;
      return;
    }
    _result = null;
    unawaited(_loadHighlight());
  }

  Future<void> _loadHighlight() async {
    final code = widget.node.code;
    final language = widget.node.language;
    if (HighlighterService.instance.shouldSkipHighlight(code, language)) {
      return;
    }
    try {
      final result = await HighlighterService.instance.highlightResultAsync(
        code,
        language: language,
      );
      if (mounted &&
          widget.node.code == code &&
          widget.node.language == language) {
        setState(() {
          _result = result;
          _cachedWrappedSpan = null;
        });
      }
    } catch (_) {
      // 高亮失败保持纯文本展示
    }
  }

  String _resolveLanguageLabel(BuildContext context) {
    final detected = _result?.detectedLanguage;
    if (detected != null && detected.isNotEmpty) {
      return detected;
    }
    final raw = widget.node.language?.trim() ?? '';
    if (raw.isEmpty || raw == 'auto') {
      // 正在后台探测时显示“代码”，确认未命中语言后显示“纯文本”
      return _result == null
          ? context.l10n.codeBlock_code
          : context.l10n.codeBlock_plainText;
    }
    final first = raw.split(RegExp(r'\s+')).first.toLowerCase();
    if (first == 'plaintext' ||
        first == 'plain' ||
        first == 'text' ||
        first == 'txt' ||
        first == 'nohighlight' ||
        first == 'none') {
      return context.l10n.codeBlock_plainText;
    }
    return first.toUpperCase();
  }

  Widget _buildWrappedCodeText(
    BuildContext context,
    TextStyle baseStyle,
    Map<String, TextStyle> syntax,
  ) {
    final spans = _result?.spans;
    if (spans == null || spans.isEmpty) {
      return Text(widget.node.code, style: baseStyle, softWrap: true);
    }

    final baseColor = baseStyle.color;
    if (_cachedWrappedSpan == null ||
        !identical(_cachedSyntax, syntax) ||
        _cachedBaseColor != baseColor) {
      _cachedWrappedSpan = HighlighterService.instance.spansToTextSpan(
        widget.node.code,
        spans,
        syntax: syntax,
        baseStyle: baseStyle,
      );
      _cachedSyntax = syntax;
      _cachedBaseColor = baseColor;
    }
    return Text.rich(_cachedWrappedSpan!, softWrap: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final screenshotMode = ScreenshotMode.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final syntax = context.appColors.syntax;

    final baseStyle = TextStyle(
      fontFamily: 'FiraCode',
      fontFamilyFallback: const ['monospace', 'Menlo', 'Courier'],
      fontSize: _kFontSize,
      height: _kLineHeight,
      color: scheme.onSurface,
    );
    final measuredLineHeight = VirtualizedCodeMetrics.measureLineHeight(
      baseStyle,
      textScaler,
    );
    final measuredCharWidth = VirtualizedCodeMetrics.measureCharWidth(
      baseStyle,
      textScaler,
    );
    final lineCount = _lineIndex.lineCount;

    final bgColor = PageBackgroundScope.contentColor(
      context,
      context.appColors.codeBackground,
    );
    final headerBg = Color.alphaBlend(
      scheme.onSurface.withValues(alpha: isDark ? 0.045 : 0.03),
      bgColor,
    );
    final borderColor = scheme.outlineVariant.withValues(
      alpha: isDark ? 0.35 : 0.45,
    );
    final dividerColor = scheme.outlineVariant.withValues(alpha: 0.25);
    final thumbColor = scheme.onSurface.withValues(alpha: 0.18);
    final cardRadius = context.shapes.borderRadius(10);
    final langLabel = _resolveLanguageLabel(context);

    final lineNumberStyle = baseStyle.copyWith(
      color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
    );

    return LayoutBuilder(
      builder: (context, cardConstraints) {
        final availableCodeWidth = cardConstraints.maxWidth.isFinite
            ? math.max(
                1.0,
                cardConstraints.maxWidth -
                    _lineNumberWidth -
                    _kCodePadding * 2 -
                    2.0,
              )
            : 320.0;

        final Float64List? wrapLineTops = (!screenshotMode && _wrap)
            ? _obtainWrapLineTops(
                wrapWidth: availableCodeWidth,
                lineHeight: measuredLineHeight,
                charWidth: measuredCharWidth,
                baseStyle: baseStyle,
                textScaler: textScaler,
              )
            : null;

        final bodyTextHeight = wrapLineTops != null && wrapLineTops.isNotEmpty
            ? wrapLineTops[wrapLineTops.length - 1]
            : lineCount * measuredLineHeight;
        final contentHeight = bodyTextHeight + _kVerticalPadding;
        final isCollapsible =
            !screenshotMode && contentHeight > _kCollapsedMaxHeight;
        final isCollapsed = isCollapsible && !_expanded;

        Widget buildBody() {
          if (screenshotMode) {
            final selectableWrapped = widget.wrapSelectable(
              clipBoundsKey: null,
              child: _buildWrappedCodeText(context, baseStyle, syntax),
            );
            return Padding(
              padding: const EdgeInsets.all(_kCodePadding),
              child: selectableWrapped,
            );
          }

          // 非换行与自动换行统一保留行号列与相同的纵向滚动骨架：
          // 1) 自动换行时行号精准对齐各逻辑行首行（折行续行留空）；
          // 2) 切态不卸载重建纵向 SingleChildScrollView，杜绝 ScrollController 双挂载。
          final lineColumn = Container(
            width: _lineNumberWidth,
            decoration: BoxDecoration(
              border: Border(right: BorderSide(color: dividerColor)),
              color: scheme.onSurface.withValues(alpha: isDark ? 0.025 : 0.02),
            ),
            child: SelectionContainer.disabled(
              child: RepaintBoundary(
                child: VirtualizedLineNumberGutter(
                  lineCount: lineCount,
                  lineHeight: measuredLineHeight,
                  width: _lineNumberWidth,
                  textStyle: lineNumberStyle,
                  verticalPadding: _kCodePadding,
                  wrapLineTops: wrapLineTops,
                  collapsedViewportHeight: isCollapsed
                      ? _kCollapsedMaxHeight
                      : null,
                  collapsedScrollController: isCollapsed ? _vController : null,
                ),
              ),
            ),
          );

          final selectableVirtualCode = widget.wrapSelectable(
            clipBoundsKey: isCollapsed ? _viewportKey : null,
            child: VirtualizedCodeView(
              code: widget.node.code,
              lineIndex: _lineIndex,
              spans: _result?.spans,
              syntax: syntax,
              baseStyle: baseStyle,
              lineHeight: measuredLineHeight,
              minWidth: availableCodeWidth,
              wrapWidth: _wrap ? availableCodeWidth.floorToDouble() : null,
              wrapLineTops: wrapLineTops,
            ),
          );

          final codeContent = _wrap
              ? Padding(
                  padding: const EdgeInsets.all(_kCodePadding),
                  child: selectableVirtualCode,
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  controller: _hController,
                  padding: const EdgeInsets.all(_kCodePadding),
                  child: selectableVirtualCode,
                );

          final codeArea = isCollapsed
              ? RawScrollbar(
                  controller: _vController,
                  thumbVisibility: false,
                  thickness: 4,
                  radius: context.shapes.radius(2),
                  padding: const EdgeInsets.only(right: 2, top: 2, bottom: 2),
                  thumbColor: thumbColor,
                  child: SingleChildScrollView(
                    controller: _vController,
                    child: codeContent,
                  ),
                )
              : codeContent;

          final row = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              lineColumn,
              Expanded(child: codeArea),
            ],
          );

          if (isCollapsed) {
            return SizedBox(
              key: _viewportKey,
              height: _kCollapsedMaxHeight,
              child: row,
            );
          }
          return row;
        }

        final showBottomFade = isCollapsed && !_atBottom;
        final bodyStack = Stack(
          children: [
            buildBody(),
            if (showBottomFade) ...[
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 44,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          bgColor.withValues(alpha: 0),
                          bgColor.withValues(alpha: 0.94),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 6,
                child: Center(
                  child: SelectionContainer.disabled(
                    child: FluxSurface(
                      color: Color.alphaBlend(
                        scheme.onSurface.withValues(
                          alpha: isDark ? 0.08 : 0.06,
                        ),
                        bgColor,
                      ),
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(12),
                        side: BorderSide(color: borderColor),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: FluxPressable(
                        onTap: () => _setView(expanded: true),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 3,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              AppIcon(
                                AppIcons.chevronDown,
                                size: 14,
                                color: scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                context.l10n.codeBlock_expand,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        );

        return Container(
          decoration: ShapeDecoration(
            color: bgColor,
            shape: RoundedSuperellipseBorder(
              borderRadius: cardRadius,
              side: BorderSide(color: borderColor),
            ),
          ),
          child: ClipRSuperellipse(
            borderRadius: cardRadius,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                // 顶栏（不参与选区）
                SelectionContainer.disabled(
                  child: Container(
                    color: headerBg,
                    padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
                    child: Row(
                      children: [
                        BlurReplaceSwitcher(
                          preset: BlurTransitionPreset.micro,
                          child: Text(
                            langLabel,
                            key: ValueKey(langLabel),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurfaceVariant,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                        if (lineCount >= 2) ...[
                          const SizedBox(width: 6),
                          Text(
                            context.l10n.codeBlock_linesCount(lineCount),
                            style: TextStyle(
                              fontSize: 11,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.62,
                              ),
                            ),
                          ),
                        ],
                        if (widget.node.aiGenerated) ...[
                          const SizedBox(width: 8),
                          const AiContentBadge(),
                        ],
                        const Spacer(),
                        if (!screenshotMode) ...[
                          _CodeHeaderIconButton(
                            tooltip: _wrap
                                ? context.l10n.codeBlock_wrapOff
                                : context.l10n.codeBlock_wrapOn,
                            active: _wrap,
                            onTap: () => _setView(wrap: !_wrap),
                            child: BlurReplaceSwitcher(
                              preset: BlurTransitionPreset.micro,
                              child: AppIcon(
                                AppIcons.wrapText,
                                fill: _wrap ? 1 : 0,
                                key: ValueKey(_wrap),
                                size: 15,
                                color: _wrap
                                    ? context.emphasis.selected
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (isCollapsible) ...[
                            const SizedBox(width: 2),
                            _CodeHeaderIconButton(
                              tooltip: _expanded
                                  ? context.l10n.codeBlock_collapse
                                  : context.l10n.codeBlock_expand,
                              active: _expanded,
                              onTap: () => _setView(expanded: !_expanded),
                              child: BlurReplaceSwitcher(
                                preset: BlurTransitionPreset.micro,
                                child: AppIcon(
                                  _expanded
                                      ? AppIcons.fold
                                      : AppIcons.unfold,
                                  key: ValueKey(_expanded),
                                  size: 16,
                                  color: _expanded
                                      ? context.emphasis.selected
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(width: 2),
                          CodeBlockCopyButton(code: widget.node.code),
                        ],
                      ],
                    ),
                  ),
                ),
                Container(height: 1, color: dividerColor),
                // 正文：中短代码块展开/收起用平滑过渡，超长代码块直接切态防外层列表抖动
                if (lineCount <= _kAnimatedExpandMaxLines)
                  AnimatedSize(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: bodyStack,
                  )
                else
                  bodyStack,
              ],
            ),
          ),
        );
      },
    );
  }
}
