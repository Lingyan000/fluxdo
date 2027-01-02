import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:super_clipboard/super_clipboard.dart';

import '../../l10n/s.dart';
import '../../models/sticker.dart';
import '../markdown_editor/sticker_favorite_ui.dart';
import '../../utils/adaptive_menu.dart';
import '../../utils/image_save_utils.dart';
import '../../utils/image_format.dart';
import '../../utils/image_tool_bytes.dart';
import '../../utils/platform_utils.dart';
import '../../utils/share_utils.dart';
import '../../models/topic.dart';
import '../../pages/image_viewer_page.dart';
import '../../services/discourse_cache_manager.dart';
import '../../services/toast_service.dart';
import 'app_bottom_sheet.dart';
import 'app_context_menu.dart';
import '../../utils/quote_builder.dart';
import '../content/animated_svg_view.dart';
import '../content/discourse_html_content/image_utils.dart';
import '../content/image_refresh_scope.dart';
import '../content/svg_view.dart';

/// 复制和分享放在首排，图片工具、保存与收藏、引用和退出分别成组。
enum ImageViewerMenuGroup { transfer, tools, image, quote, exit }

/// 帖内图片移交给浮层的预览内容和来源。
class ImageLiftSpec {
  const ImageLiftSpec({
    required this.sourceContext,
    required this.previewBuilder,
    this.press = const FluxContextMenuPress.longPress(),
    this.sourceRadius = 0,
    this.onPreviewTap,
  });

  /// 通过来源上下文读取图像所在的可见区域。
  final BuildContext sourceContext;

  /// 预览填满可用区域，复用源图的解码结果。
  final WidgetBuilder previewBuilder;

  final FluxContextMenuPress press;

  /// 来源圆角的设计值。
  final double sourceRadius;

  /// 点按预览默认查看大图，没有查看操作时关闭菜单。
  final VoidCallback? onPreviewTap;
}

/// 图片上下文菜单
///
/// 提供统一的图片操作菜单，可在内容页和图片查看页复用。
/// 按可用空间和输入方式展示图片预览、指针菜单或底部操作列表。
class ImageContextMenu {
  ImageContextMenu._();

  /// 显示图片上下文菜单
  ///
  /// [imageUrl] 图片 URL（会自动转换为原图 URL）
  /// [showViewFullImage] 是否显示「查看大图」选项（图片查看页内不需要）
  /// [post] 帖子对象（用于引用功能，为 null 时隐藏引用选项）
  /// [topicId] 话题 ID（用于引用功能）
  /// [onQuoteImage] 引用回调（打开回复框），为 null 时隐藏「引用」选项
  /// [position] 无提升预览的入口在右键时传入鼠标全局位置。
  /// [onClose] 关闭回调（图片查看页内传入，显示「关闭」选项）
  /// [heroTag] 源缩略图的 Hero tag(「查看大图」打开查看器时飞行转场用)
  /// [lift] 提供源图位置与预览。帖子中长按可浮起图片并展开操作列表；
  /// 在查看器内或源图不可见时，按输入方式展示普通操作菜单。
  static void show({
    required BuildContext context,
    required String imageUrl,
    bool showViewFullImage = true,
    Post? post,
    int? topicId,
    void Function(String quote, Post post)? onQuoteImage,
    Offset? position,
    VoidCallback? onClose,
    VoidCallback? onEdit,
    VoidCallback? onRecognize,
    VoidCallback? onTranslate,
    String? editLabel,
    String? editHint,
    Widget? sheetFooter,
    // 引用/复制引用用的 markdown(理想情况是 `![alt](upload://sha1.ext)`,
    // 对齐 Web 端「复制引用」原样保留图片格式的行为)。为 null 时(如
    // cooked 里找不到匹配 img)降级用 `![image](CDN 完整 URL)`。
    String? quoteMarkdown,
    String? heroTag,
    ImageLiftSpec? lift,

    /// 原始文件名(接口/cooked 提供):分享与「查看大图」的命名依据。
    String? fileName,
  }) {
    final originalUrl = DiscourseImageUtils.getOriginalUrl(imageUrl);

    final actions = _imageActions(
      context: context,
      originalUrl: originalUrl,
      imageUrl: imageUrl,
      showViewFullImage: showViewFullImage,
      post: post,
      topicId: topicId,
      onQuoteImage: onQuoteImage,
      quoteMarkdown: quoteMarkdown,
      heroTag: heroTag,
      fileName: fileName,
      onClose: onClose,
      onEdit: onEdit,
      onRecognize: onRecognize,
      onTranslate: onTranslate,
      editLabel: editLabel,
    );

    final press = position != null
        ? FluxContextMenuPress.secondaryTap(position)
        : lift?.press ?? const FluxContextMenuPress.longPress();
    if (lift != null && lift.sourceContext.mounted) {
      final previewTap =
          lift.onPreviewTap ??
          actions.where((action) => action.id == 'viewFull').firstOrNull?.run;
      final svgSession = SvgPresentationScope.of(lift.sourceContext);
      final svgRevision = SvgPresentationScope.revisionOf(lift.sourceContext);
      final opened = showAppContextMenu(
        previewFit: FluxContextMenuPreviewFit.contain,
        context: lift.sourceContext,
        previewBuilder: (context) => SvgPresentationScope(
          session: svgSession,
          revision: svgRevision,
          child: DiscourseSvgView.isKnownSvg(imageUrl)
              ? DiscourseSvgView(url: imageUrl)
              : Builder(builder: lift.previewBuilder),
        ),
        sourceRadius: lift.sourceRadius,
        onPreviewTap: previewTap,
        press: press,
        actions: [
          for (final action in actions)
            FluxContextMenuAction(
              icon: AppIcon(action.icon, size: 20),
              label: action.label,
              onTap: action.run,
            ),
        ],
      );
      if (opened) return;
    }
    final pointer = press.position;
    if (press.secondary && pointer != null) {
      final overlay = Overlay.maybeOf(context)?.context.findRenderObject();
      if (overlay is RenderBox && overlay.hasSize) {
        final anchor = overlay.globalToLocal(pointer);
        showFluxMenu<_ImageAction>(
          context: context,
          position: RelativeRect.fromRect(
            anchor & Size.zero,
            Offset.zero & overlay.size,
          ),
          items: [
            for (final action in actions) ...[
              if (action.id == 'close') const FluxMenuDivider(),
              FluxMenuItem(
                value: action,
                child: _MenuItemRow(icon: action.icon, label: action.label),
              ),
            ],
          ],
        ).then((action) {
          if (context.mounted) action?.run();
        });
        return;
      }
    }
    showActionSheet(context, [
      for (final action in actions) action.menuItem(editHint: editHint),
    ], footer: sheetFooter).then((run) {
      if (context.mounted) run?.call();
    });
  }

  static _ImageAction _copyLinkAction(
    BuildContext context,
    String originalUrl,
  ) => _ImageAction('copyLink', AppIcons.link, context.l10n.image_copyLink, () {
    Clipboard.setData(ClipboardData(text: originalUrl));
    ToastService.showSuccess(S.current.common_linkCopied);
  }, group: ImageViewerMenuGroup.transfer);

  static _ImageAction _stickerAction(
    BuildContext context,
    String originalUrl,
    String imageUrl,
    String? fileName,
  ) => _ImageAction(
    'favoriteSticker',
    AppIcons.stickerOutline,
    context.l10n.sticker_saveImageAsSticker,
    () => _saveAsSticker(
      context,
      originalUrl: originalUrl,
      displayUrl: ImageDataUri.hasScheme(imageUrl) ? originalUrl : imageUrl,
      fileName: fileName,
    ),
    group: ImageViewerMenuGroup.image,
  );

  static List<_ImageAction> _imageActions({
    required BuildContext context,
    required String originalUrl,
    required String imageUrl,
    required bool showViewFullImage,
    Post? post,
    int? topicId,
    void Function(String quote, Post post)? onQuoteImage,
    String? quoteMarkdown,
    String? heroTag,
    String? fileName,
    VoidCallback? onClose,
    VoidCallback? onEdit,
    VoidCallback? onRecognize,
    VoidCallback? onTranslate,
    String? editLabel,
  }) {
    final svgAnimation = AnimatedSvgPlaybackRegistry.lookup(
      originalUrl,
      fallbackUrl: imageUrl,
    );
    // 内嵌图片没有可复用的外链。收藏会把整个地址写进偏好设置和发帖内容。
    final inline = ImageDataUri.hasScheme(originalUrl);
    final quoteSource =
        quoteMarkdown ?? (inline ? '[image]' : '![image]($originalUrl)');
    return [
      if (svgAnimation != null)
        _ImageAction(
          'toggleSvgAnimation',
          svgAnimation.isPlaying ? AppIcons.pauseCircle : AppIcons.playCircle,
          svgAnimation.isPlaying
              ? S.current.image_pauseAnimation
              : S.current.image_playAnimation,
          svgAnimation.toggle,
        ),
      if (onEdit != null)
        _ImageAction(
          'edit',
          AppIcons.compose,
          editLabel ?? S.current.imageUpload_editImage,
          onEdit,
        ),
      if (onRecognize != null)
        _ImageAction(
          'recognize',
          AppIcons.scan,
          S.current.imageViewer_recognizeText,
          onRecognize,
        ),
      if (onTranslate != null)
        _ImageAction(
          'translate',
          AppIcons.translate,
          S.current.imageViewer_translateImage,
          onTranslate,
        ),
      if (showViewFullImage)
        _ImageAction(
          'viewFull',
          AppIcons.zoomIn,
          S.current.image_viewFull,
          () {
            if (!context.mounted) return;
            ImageViewerPage.open(
              context,
              originalUrl,
              thumbnailUrl: imageUrl,
              heroTag: heroTag,
              filenames: [fileName],
            );
          },
        ),
      _ImageAction(
        'copyImage',
        AppIcons.copy,
        S.current.image_copyImage,
        () => _copyImage(originalUrl),
        group: ImageViewerMenuGroup.transfer,
      ),
      if (!inline) _copyLinkAction(context, originalUrl),
      _ImageAction(
        'save',
        AppIcons.download,
        ImageSaveUtils.actionLabel,
        () => _saveImage(originalUrl, fileName: fileName),
        group: ImageViewerMenuGroup.image,
      ),
      if (!inline)
        _stickerAction(context, originalUrl, imageUrl, fileName),
      if (ShareUtils.canShareFiles)
        _ImageAction(
          'share',
          AppIcons.share,
          S.current.common_shareImage,
          () => _shareImage(originalUrl, fileName: fileName),
          group: ImageViewerMenuGroup.transfer,
        ),
      if (post != null && topicId != null && onQuoteImage != null)
        _ImageAction(
          'quote',
          AppIcons.quote,
          S.current.common_quote,
          () => onQuoteImage(
            QuoteBuilder.build(
              markdown: quoteSource,
              displayName: post.name,
              username: post.username,
              postNumber: post.postNumber,
              topicId: topicId,
            ),
            post,
          ),
          group: ImageViewerMenuGroup.quote,
        ),
      if (post != null && topicId != null)
        _ImageAction(
          'copyQuote',
          AppIcons.copyQuote,
          S.current.common_copyQuote,
          () {
            final quote = QuoteBuilder.build(
              markdown: quoteSource,
              displayName: post.name,
              username: post.username,
              postNumber: post.postNumber,
              topicId: topicId,
            );
            Clipboard.setData(ClipboardData(text: quote));
            ToastService.showSuccess(S.current.common_quoteCopied);
          },
          group: ImageViewerMenuGroup.quote,
        ),
      if (onClose != null)
        _ImageAction(
          'close',
          AppIcons.close,
          S.current.common_close,
          onClose,
          group: ImageViewerMenuGroup.exit,
        ),
    ];
  }

  /// 查看器的完整菜单和底栏补充菜单共用同一面板。
  /// 桌面没有鼠标锚点时保留居中列表和原始操作顺序。
  static Future<VoidCallback?> showActionSheet(
    BuildContext context,
    List<AdaptiveMenuItem<VoidCallback>> items, {
    Widget? footer,
  }) {
    if (!PlatformUtils.isDesktop) {
      return showAdaptiveMenu<VoidCallback>(
        context: context,
        items: items,
        mobileQuickGroup: ImageViewerMenuGroup.transfer,
        mobileFooter: footer,
      );
    }
    return AppBottomSheet.show<VoidCallback>(
      context: context,
      contentPadding: EdgeInsets.zero,
      builder: (ctx) {
        return ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            for (final item in items)
              FluxListRow(
                leading: item.buildIcon(),
                title: Text(item.label),
                subtitle: item.subtitle == null ? null : Text(item.subtitle!),
                onTap: () => Navigator.pop(ctx, item.value),
              ),
            ?footer,
          ],
        );
      },
    );
  }

  /// 复制图片到剪贴板
  static Future<void> _copyImage(String imageUrl) async {
    try {
      final bytes = await BlobImageCache.fetch(
        BlobImageCache.contentBucket,
        imageUrl,
      );
      if (bytes.isEmpty) {
        ToastService.showError(S.current.image_fetchFailed);
        return;
      }
      final clipboard = SystemClipboard.instance;
      if (clipboard == null) {
        ToastService.showError(S.current.common_clipboardUnavailable);
        return;
      }
      final item = DataWriterItem();
      final png =
          ImageDataUri.hasScheme(imageUrl) &&
              ImageDataUri.extension(imageUrl) != 'png'
          ? await ImageToolBytes.png(bytes)
          : bytes;
      item.add(Formats.png(png));
      await clipboard.write([item]);
      ToastService.showSuccess(S.current.image_copied);
    } catch (e) {
      debugPrint('[ImageContextMenu] copyImage error: $e');
      ToastService.showError(S.current.image_copyFailed);
    }
  }

  /// 保存图片（移动端进相册、桌面端另存为文件）
  static Future<void> _saveImage(String imageUrl, {String? fileName}) async {
    try {
      final bytes = await BlobImageCache.fetch(
        BlobImageCache.contentBucket,
        imageUrl,
      );
      // 命名与分享同口径：原始文件名 → URL 末段 → 时间戳，逐级回退
      final base =
          ShareUtils.safeFileBaseName(fileName) ??
          'fluxdo_${DateTime.now().millisecondsSinceEpoch}';
      final ext = BlobImageCache.httpUrlExtension(imageUrl);
      await ImageSaveUtils.saveBytes(bytes, fileName: '$base.$ext');
    } catch (e) {
      debugPrint('[ImageContextMenu] saveImage error: $e');
      ToastService.showError(S.current.share_saveFailed);
    }
  }

  /// 收藏为表情:图片本来就在论坛 CDN 上,只记录地址与尺寸,不重新上传。
  /// 尺寸从原图字节读(通常已在缓存里),发送时生成带尺寸的图片语法。
  static Future<void> _saveAsSticker(
    BuildContext context, {
    required String originalUrl,
    required String displayUrl,
    String? fileName,
  }) async {
    try {
      final bytes = await BlobImageCache.fetch(
        BlobImageCache.contentBucket,
        originalUrl,
      );
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width;
      final height = descriptor.height;
      descriptor.dispose();
      buffer.dispose();
      final name =
          ShareUtils.safeFileBaseName(fileName) ??
          Uri.tryParse(originalUrl)?.pathSegments.lastOrNull
              ?.split('.')
              .first ??
          'sticker';
      final item = StickerItem(
        id: 'fav:$originalUrl',
        name: name,
        url: originalUrl,
        // 帖子里显示的是压缩版,缩略图优先用它
        displayUrl: displayUrl != originalUrl ? displayUrl : null,
        width: width,
        height: height,
        groupId: '',
      );
      if (!context.mounted) return;
      await favoriteSticker(context, item);
    } catch (e) {
      debugPrint('[ImageContextMenu] saveAsSticker error: $e');
      ToastService.showError(S.current.sticker_favoriteFailed);
    }
  }

  /// 分享图片
  static Future<void> _shareImage(String imageUrl, {String? fileName}) async {
    try {
      final file = await BlobImageCache.getFile(
        BlobImageCache.contentBucket,
        imageUrl,
      );
      // 复制为可读文件名的临时文件再分享(缓存文件按 md5 寻址):
      // 原始文件名(接口/cooked) → URL 末段 → 时间戳,逐级回退。
      await ShareUtils.shareImageFile(
        file,
        ext: BlobImageCache.httpUrlExtension(imageUrl),
        fileName: fileName,
        urlHint: imageUrl,
      );
    } catch (e) {
      debugPrint('[ImageContextMenu] shareImage error: $e');
      ToastService.showError(S.current.common_shareFailed);
    }
  }
}

/// 各种图片菜单共用的操作与展示顺序。
class _ImageAction {
  const _ImageAction(
    this.id,
    this.icon,
    this.label,
    this.run, {
    this.group = ImageViewerMenuGroup.tools,
  });

  final String id;
  final AppIconSpec icon;
  final String label;
  final ImageViewerMenuGroup group;

  /// 纯动作,不含任何菜单关闭逻辑(关闭由菜单外壳负责)。
  final VoidCallback run;

  AdaptiveMenuItem<VoidCallback> menuItem({
    String? editHint,
  }) => AdaptiveMenuItem(
    mobileGroup: group,
    value: run,
    icon: icon,
    label: group == ImageViewerMenuGroup.exit && !PlatformUtils.isDesktop
        ? S.current.common_exitPreview
        : label,
    subtitle: id == 'edit' ? editHint : null,
  );
}

/// Popup Menu 菜单项行（图标 + 文字）
class _MenuItemRow extends StatelessWidget {
  final AppIconSpec icon;
  final String label;

  const _MenuItemRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        AppIcon(icon, size: 20),
        const SizedBox(width: 12),
        Text(label),
      ],
    );
  }
}
