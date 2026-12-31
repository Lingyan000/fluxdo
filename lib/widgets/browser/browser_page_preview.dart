import 'dart:typed_data';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../services/browser_favicons.dart';
import '../../services/browser_navigation.dart';
import '../../services/browser_tabs.dart';

/// 当前页标题直接取加载回调的最新值，后台页读取切走时保存的会话。
String browserTabLabel(
  BuildContext context, {
  required bool startPage,
  required String title,
  required String url,
}) {
  if (startPage) return context.l10n.webview_startPage;
  if (title.isNotEmpty) return title;
  final host = browserDisplayHost(url);
  return host.isEmpty ? context.l10n.webview_newPage : host;
}

/// 横移整块内容而不改变网页尺寸。没有预览时，当前网页仍可跟手移动。
class BrowserPageSlide extends StatelessWidget {
  const BrowserPageSlide({
    super.key,
    required this.offset,
    required this.dragging,
    required this.neighbor,
    required this.incoming,
    this.previewBuilder,
    required this.child,
  });
  final Animation<double> offset;
  final bool dragging;
  final BrowserTabSession? neighbor, incoming;
  final Widget Function(BrowserTabSession)? previewBuilder;
  final Widget child;

  Widget _preview(BrowserTabSession tab) => IgnorePointer(
    child: ExcludeFocus(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: previewBuilder?.call(tab) ?? BrowserPagePreview(session: tab),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final preview = dragging && neighbor != null ? _preview(neighbor!) : null;
    final handoff = incoming == null ? null : _preview(incoming!);
    return LayoutBuilder(
      builder: (_, bounds) => AnimatedBuilder(
        animation: offset,
        child: child,
        builder: (_, content) {
          final dx = dragging ? offset.value : 0.0;
          return ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Transform.translate(offset: Offset(dx, 0), child: content),
                if (preview != null)
                  Transform.translate(
                    offset: Offset(
                      dx + (dx < 0 ? bounds.maxWidth : -bounds.maxWidth),
                      0,
                    ),
                    child: preview,
                  ),
                ?handoff,
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 图标晚于网页到达时只更新图片，不改变标签宽度或列表行高。
class BrowserSiteIcon extends StatelessWidget {
  const BrowserSiteIcon({
    super.key,
    required this.url,
    required this.size,
    this.color,
    this.fallback,
  });

  final String url;
  final double size;
  final Color? color;
  final Widget? fallback;

  @override
  Widget build(BuildContext context) {
    final icon = BrowserFavicons.instance.lookup(url);
    final placeholder =
        fallback ?? AppIcon(AppIcons.network, size: size, color: color);
    if (icon == null) return placeholder;
    return ValueListenableBuilder<Uint8List?>(
      valueListenable: icon,
      child: placeholder,
      builder: (context, bytes, child) => bytes == null
          ? child!
          : Image.memory(
              bytes,
              key: ObjectKey(icon),
              width: size,
              height: size,
              fit: BoxFit.contain,
              excludeFromSemantics: true,
              frameBuilder: (_, image, frame, _) =>
                  frame == null ? child! : image,
              errorBuilder: (_, _, _) => child!,
            ),
    );
  }
}

/// 收藏和历史保留原有的域名首字作为无图时的占位。
class BrowserSiteMark extends StatelessWidget {
  const BrowserSiteMark({
    super.key,
    this.url,
    this.small = false,
    this.dimension,
  });
  final double? dimension;
  final String? url;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final host = browserDisplayHost(url ?? '');
    final theme = FluxTheme.of(context);
    final size = dimension ?? (small ? 28.0 : 48.0);
    return Container(
      alignment: Alignment.center,
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: small
            ? theme.colorScheme.secondaryContainer
            : theme.colorScheme.surface,
        border: small
            ? null
            : Border.all(
                color: theme.colorScheme.outlineVariant.withValues(alpha: .64),
              ),
        borderRadius: context.shapes.borderRadius(small ? 9 : 16),
      ),
      child: ExcludeSemantics(
        child: host.isEmpty
            ? AppIcon(
                url == null ? AppIcons.bookmarks : AppIcons.network,
                color: context.emphasis.accent,
              )
            : BrowserSiteIcon(
                url: url!,
                size: size * .7,
                fallback: Text(
                  host.characters.first.toUpperCase(),
                  textScaler: TextScaler.noScaling,
                  style:
                      (small
                              ? theme.textTheme.labelLarge
                              : theme.textTheme.titleLarge)
                          ?.copyWith(color: context.emphasis.accent),
                ),
              ),
      ),
    );
  }
}

class BrowserStartMark extends StatelessWidget {
  const BrowserStartMark({super.key});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      AppIcon(AppIcons.compass, size: 40, color: context.emphasis.accent),
      const SizedBox(width: 10),
      Flexible(
        child: Text(
          context.l10n.webview_brand,
          maxLines: 1,
          style: FluxTheme.of(context).textTheme.headlineLarge
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}

/// 交互期间只移动预览，原生网页保持原来的布局尺寸。
class BrowserPagePreview extends StatelessWidget {
  const BrowserPagePreview({
    super.key,
    required this.session,
    this.showTitle = true,
  });
  final BrowserTabSession session;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    if (session.isStartPage) {
      // 起始页没有原生截图。复用实际标题和搜索框样式，不再创建可交互的列表或输入节点。
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [colors.primaryContainer, colors.surfaceContainerLow],
          ),
        ),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(
              width: 390,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BrowserStartMark(),
                  const SizedBox(height: 26),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: FluxSurface(
                      color: colors.surface,
                      borderRadius: context.shapes.borderRadius(28),
                      child: SizedBox(
                        height: 56,
                        child: Row(
                          children: [
                            const SizedBox(width: 18),
                            AppIcon(
                              AppIcons.magnifier,
                              size: 22,
                              color: colors.onSurfaceVariant,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                context.l10n.webview_addressHint,
                                style: FluxTheme.of(context)
                                    .textTheme
                                    .bodyLarge,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 90),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final icon = BrowserSiteIcon(
      url: session.url,
      size: 40,
      color: context.emphasis.accent,
    );
    Widget placeholder() => ColoredBox(
      color: colors.surface,
      child: !showTitle
          ? Center(
              child: FittedBox(fit: BoxFit.scaleDown, child: icon),
            )
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    icon,
                    const SizedBox(height: 16),
                    Flexible(
                      child: Text(
                        session.title.isEmpty
                            ? browserDisplayHost(session.url)
                            : session.title,
                        maxLines: 2,
                        style: FluxTheme.of(context).textTheme.titleSmall,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
    if (session.preview == null) return placeholder();
    return ColoredBox(
      color: colors.surface,
      child: Image.memory(
        session.preview!,
        fit: BoxFit.fitWidth,
        alignment: Alignment.topCenter,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => placeholder(),
      ),
    );
  }
}
