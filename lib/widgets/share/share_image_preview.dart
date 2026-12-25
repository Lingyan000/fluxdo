import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRenderIcons;
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../models/topic.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/theme_provider.dart';
import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/image_save_utils.dart';
import '../../utils/screenshot_utils.dart';
import '../common/image_capture_scope.dart';
import 'share_image_options.dart';
import 'share_image_style.dart';
import 'share_image_widget.dart';

export 'share_image_style.dart';

/// 接收阅读页已经选好的楼层。返回修改时保留选择，点关闭才结束这一轮分享。
class ShareImagePreview extends ConsumerStatefulWidget {
  const ShareImagePreview({
    super.key,
    required this.detail,
    required this.posts,
  }) : assert(posts.length > 0);

  final TopicDetail detail;
  final List<Post> posts;

  static Future<bool?> show(
    BuildContext context,
    TopicDetail detail, {
    required List<Post> posts,
  }) {
    return showAppBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      constraints: const BoxConstraints(maxWidth: 920),
      builder: (_) => ShareImagePreview(detail: detail, posts: posts),
    );
  }

  @override
  ConsumerState<ShareImagePreview> createState() => _ShareImagePreviewState();
}

enum _Action { save, share }

class _ShareImagePreviewState extends ConsumerState<ShareImagePreview> {
  static const _layoutKey = 'pref_share_image_layout';
  final _boundary = GlobalKey();
  final _images = ImageCaptureController();
  final _scroll = ScrollController();
  late ShareImageTheme _palette;
  late ShareImageLayout _layout;
  _Action? _action;
  bool _fitAll = false;
  double _readingOffset = 0;
  static const _padding = EdgeInsets.fromLTRB(22, 6, 22, 18);

  @override
  void initState() {
    super.initState();
    _palette = ShareImageTheme.fromIndex(
      ref.read(preferencesProvider).shareImageThemeIndex,
    );
    final saved = ref.read(sharedPreferencesProvider).getString(_layoutKey);
    _layout =
        ShareImageLayout.values
            .where((layout) => layout.name == saved)
            .firstOrNull ??
        ShareImageLayout.mountain;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _selectPalette(ShareImageTheme palette) {
    if (_palette == palette) return;
    setState(() => _palette = palette);
    ref
        .read(preferencesProvider.notifier)
        .setShareImageThemeIndex(palette.index);
  }

  void _selectLayout(ShareImageLayout layout) {
    if (_layout == layout) return;
    setState(() => _layout = layout);
    ref.read(sharedPreferencesProvider).setString(_layoutKey, layout.name);
  }

  void _toggleZoom({double? fraction}) {
    if (_action != null) return;
    if (!_fitAll) {
      _readingOffset = _scroll.hasClients ? _scroll.offset : 0;
      setState(() => _fitAll = true);
      return;
    }
    setState(() => _fitAll = false);
    // 等适应宽度后的滚动范围确定。点全图时把该段居中，用按钮切换则返回原位。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _fitAll || !_scroll.hasClients) return;
      final position = _scroll.position;
      final viewport = position.viewportDimension;
      final height = position.maxScrollExtent + viewport - _padding.vertical;
      final target = fraction == null
          ? _readingOffset
          : _padding.top + fraction * height - viewport / 2;
      _scroll.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    });
  }

  void _zoomAt(TapUpDetails tap) {
    final height = _boundary.currentContext?.size?.height;
    if (height != null && height > 0) {
      _toggleZoom(fraction: tap.localPosition.dy / height);
    }
  }

  Future<bool> _confirmMissingImages() async {
    final l10n = context.l10n;
    return await showAppDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(l10n.share_missingImages),
            content: Text(l10n.share_missingImagesHint),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(l10n.common_back),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(l10n.share_exportAnyway),
              ),
            ],
          ),
        ) ??
        false;
  }

  bool get _active => mounted && ModalRoute.isCurrentOf(context) != false;

  Future<void> _export(_Action action) async {
    if (_action != null || widget.posts.isEmpty) return;
    final l10n = context.l10n;
    setState(() => _action = action);
    try {
      final ready = await _images.waitForPaint();
      if (!_active) return;
      if (!ready) {
        if (!await _confirmMissingImages()) return;
        await WidgetsBinding.instance.endOfFrame;
        if (!_active) return;
      }
      final bytes = await ScreenshotUtils.captureWidget(_boundary);
      if (!_active) return;
      if (bytes == null) {
        ToastService.showError(l10n.share_screenshotFailed);
        return;
      }
      if (action == _Action.save) {
        await ScreenshotUtils.saveToGallery(bytes);
      } else {
        await ScreenshotUtils.shareImage(bytes);
      }
    } catch (error) {
      debugPrint('[ShareImagePreview] $action error: $error');
      if (mounted) {
        ToastService.showError(
          action == _Action.save
              ? l10n.share_saveFailed
              : l10n.common_shareFailed,
        );
      }
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Widget _toolbar() {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final surface = theme.colorScheme.surface.withValues(alpha: .87);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton.filledTonal(
            tooltip: l10n.common_close,
            style: IconButton.styleFrom(
              backgroundColor: surface,
              foregroundColor: theme.colorScheme.onSurface,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            icon: AppIcon(AppIcons.close, size: 21),
          ),
          Flexible(
            child: Tooltip(
              message: l10n.share_selectPosts,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  backgroundColor: surface,
                  foregroundColor: theme.colorScheme.onSurface,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                onPressed: () => Navigator.of(context).pop(false),
                icon: AppIcon(AppIcons.compose, size: 16),
                label: Text(
                  l10n.share_selectedPosts(widget.posts.length),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          IconButton.filledTonal(
            tooltip: _fitAll ? l10n.share_fitWidth : l10n.share_fitAll,
            style: IconButton.styleFrom(
              backgroundColor: surface,
              foregroundColor: theme.colorScheme.onSurface,
            ),
            onPressed: _action != null ? null : _toggleZoom,
            icon: AppIcon(
              _fitAll ? AppIcons.zoomIn : AppIcons.fitWidth,
              size: 22,
            ),
          ),
        ],
      ),
    );
  }

  Widget _poster(SharePosterColors colors) {
    final theme = Theme.of(context);
    final radius = context.shapes.borderRadius(10);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(borderRadius: radius),
        shadows: [
          BoxShadow(
            color: theme.colorScheme.shadow.withValues(alpha: .17),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
          BoxShadow(
            color: theme.colorScheme.shadow.withValues(alpha: .08),
            blurRadius: 3,
          ),
        ],
      ),
      child: ClipRSuperellipse(
        borderRadius: radius,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: _fitAll ? _zoomAt : null,
          child: IgnorePointer(
            ignoring: _action != null || _fitAll,
            child: ImageCaptureScope(
              controller: _images,
              child: _PosterTheme(
                dark: colors.dark,
                child: ShareImageWidget(
                  detail: widget.detail,
                  posts: widget.posts,
                  repaintBoundaryKey: _boundary,
                  shareTheme: _palette,
                  layout: _layout,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _preview(SharePosterColors colors) {
    final theme = Theme.of(context);
    final base = theme.colorScheme.surfaceContainer;
    final tint = Color.lerp(
      base,
      colors.accent,
      theme.brightness == Brightness.dark ? .14 : .105,
    )!;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tint, base, Color.lerp(base, colors.accent, .18)!],
        ),
      ),
      child: CustomPaint(
        painter: _CanvasDots(
          theme.colorScheme.onSurface.withValues(alpha: .08),
        ),
        child: Column(
          children: [
            _toolbar(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  // 两种缩放只改变印刷区域外的约束，切换时复用正文和截图边界。
                  return SingleChildScrollView(
                    controller: _scroll,
                    padding: _padding,
                    child: SizedBox(
                      height: _fitAll
                          ? (box.maxHeight - _padding.vertical).clamp(
                              0.0,
                              double.infinity,
                            )
                          : null,
                      width: double.infinity,
                      child: Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: _poster(colors),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buttons({required bool compact}) {
    final enabled = _action == null;
    final height = compact ? 42.0 : 50.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, compact ? 7 : 14, 16, compact ? 8 : 15),
      child: Row(
        children: [
          Expanded(
            child: SizedBox(
              height: height,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                onPressed: enabled ? () => _export(_Action.save) : null,
                icon: _action == _Action.save
                    ? const LoadingSpinner(size: 18)
                    : AppIcon(AppIcons.download, size: 20),
                label: Text(
                  ImageSaveUtils.actionLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SizedBox(
              height: height,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                onPressed: enabled ? () => _export(_Action.share) : null,
                icon: _action == _Action.share
                    ? const LoadingSpinner(size: 18)
                    : AppIcon(AppIcons.share, size: 20),
                label: Text(
                  context.l10n.common_shareImage,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SharePosterColors(_layout, _palette);
    final theme = Theme.of(context);
    return FractionallySizedBox(
      heightFactor: .97,
      child: Material(
        color: theme.colorScheme.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: context.shapes.radius(28)),
        ),
        child: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, box) {
              final side =
                  box.maxWidth >= 680 ||
                  (box.maxWidth >= 520 && box.maxHeight < 450);
              final compact = box.maxHeight < 460;
              final options = ShareImageOptions(
                side: side,
                compact: compact,
                layout: _layout,
                palette: _palette,
                onLayout: _action == null ? _selectLayout : null,
                onPalette: _action == null ? _selectPalette : null,
              );
              final preview = Expanded(child: _preview(colors));
              if (side) {
                return Row(
                  children: [
                    preview,
                    SizedBox(
                      width: (box.maxWidth * .42).clamp(248.0, 356.0),
                      child: Column(
                        children: [
                          const SizedBox(height: 8),
                          Expanded(child: options),
                          _buttons(compact: compact),
                        ],
                      ),
                    ),
                  ],
                );
              }
              return Column(
                children: [
                  preview,
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: box.maxHeight * .43),
                    child: options,
                  ),
                  _buttons(compact: compact),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _CanvasDots extends CustomPainter {
  const _CanvasDots(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final dot = Paint()..color = color;
    for (var x = 9.0; x < size.width; x += 16) {
      for (var y = 8.0; y < size.height; y += 16) {
        canvas.drawCircle(Offset(x, y), .85, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_CanvasDots old) => old.color != color;
}

/// 截图使用选择的明暗和固定排版宽度，和弹框的主题、屏宽解耦。
class _PosterTheme extends StatefulWidget {
  const _PosterTheme({required this.dark, required this.child});

  final bool dark;
  final Widget child;

  @override
  State<_PosterTheme> createState() => _PosterThemeState();
}

class _PosterThemeState extends State<_PosterTheme> {
  final _themes = <bool, ThemeData>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _themes.clear();
  }

  ThemeData _buildTheme() {
    final parent = Theme.of(context);
    return ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: parent.colorScheme.primary,
        brightness: widget.dark ? Brightness.dark : Brightness.light,
      ),
      fontFamily: parent.textTheme.bodyMedium?.fontFamily,
      extensions: [context.shapes, ?parent.extension<FluxdoRenderIcons>()],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = _themes.putIfAbsent(widget.dark, _buildTheme);
    final media = MediaQuery.of(context);
    return Theme(
      data: theme,
      child: MediaQuery(
        data: media.copyWith(
          size: Size(ShareImageWidget.width, media.size.height),
          devicePixelRatio: 2,
          textScaler: TextScaler.noScaling,
        ),
        child: DefaultTextStyle(
          style: theme.textTheme.bodyMedium!,
          child: widget.child,
        ),
      ),
    );
  }
}
