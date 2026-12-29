import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:common_ui/common_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:image/image.dart' as img;
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/live_photo/live_photo_cache.dart';
import 'package:fluxdo/services/request_cancellation.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/services/navigation/app_route_observer.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/widgets/markdown_editor/image_upload_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/live_photo_upload.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_import_pipeline.dart';
import 'package:fluxdo/widgets/media_player/live_photo.dart';
import 'package:fluxdo/widgets/media_player/live_photo_playback.dart';
import 'package:fluxdo/widgets/media_player/live_photo_viewer_overlay.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:fluxdo_render/semantic_editor.dart';

import '../../helpers/discourse_cook_node.dart';
import '../../helpers/preview_fonts.dart';

const _cover = 'https://example.test/cover.png';
const _motion = 'https://example.test/motion.mp4';
const _capture = ValueKey('live-photo-capture');
const _previewImage = String.fromEnvironment(
  'LIVE_PHOTO_PREVIEW_IMAGE',
  defaultValue: '.artifacts/live-photo-web-probe/share/media/portrait.jpg',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const previewDir = String.fromEnvironment('LIVE_PHOTO_PREVIEW_DIR');
  setUp(() {
    LivePhotoCache.debugInstance = _OfflineClipCache();
    PlatformUtils.debugDesktopOverride = false;
    SharedPreferences.setMockInitialValues({});
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });
  tearDown(() {
    LivePhotoCache.debugInstance = null;
    PlatformUtils.debugDesktopOverride = null;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double width = 390,
    bool dark = false,
    double scale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await SharedPreferences.getInstance();
    final key = await ResizeImage(
      const BlobImageProvider(_cover, bucket: BlobImageCache.contentBucket),
      width: width.round(),
    ).obtainKey(ImageConfiguration.empty);
    final sample = File(_previewImage);
    final bytes = previewDir.isNotEmpty && sample.existsSync()
        ? sample.readAsBytesSync()
        : img.encodePng(img.Image(width: 48, height: 64));
    PaintingBinding.instance.imageCache.putIfAbsent(
      key,
      () => MemoryImage(bytes).resolve(ImageConfiguration.empty).completer!,
    );
    final viewerKey = await ResizeImage(
      const BlobImageProvider(_cover, bucket: BlobImageCache.originalBucket),
      width: (width > 844 ? width * 3 : 2532).round(),
      height: (width > 844 ? width * 3 : 2532).round(),
      policy: ResizeImagePolicy.fit,
    ).obtainKey(ImageConfiguration.empty);
    PaintingBinding.instance.imageCache.putIfAbsent(
      viewerKey,
      () => MemoryImage(bytes).resolve(ImageConfiguration.empty).completer!,
    );
    await tester.runAsync(() async {
      await PreloadedDataService().hydrateFromHtml(
        '<meta id="data-discourse-setup"><script id="data-preloaded" '
        'type="application/json">${jsonEncode({
          'currentUser': {'id': 1, 'username': 'tester'},
          'siteSettings': {'min_post_length': 1, 'max_post_length': 10000},
          'site': {'categories': [], 'top_tags': []},
        })}</script>',
      );
      if (previewDir.isNotEmpty) {
        await loadPreviewCjkFont();
        final fonts = jsonDecode(
          await rootBundle.loadString('FontManifest.json'),
        ) as List;
        for (final entry in fonts) {
          final family = entry['family'] as String;
          if (!family.contains('Material')) continue;
          final loader = FontLoader(family);
          for (final font in entry['fonts'] as List) {
            loader.addFont(rootBundle.load(font['asset'] as String));
          }
          await loader.load();
        }
      }
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(_NoCurrentUser.new),
          emojiGroupsProvider.overrideWith(
            (ref) => Stream.value(<String, List<Emoji>>{}),
          ),
        ],
        child: TranslationProvider(
          child: RepaintBoundary(
            key: _capture,
            child: AppWindow(
              debugShowCheckedModeBanner: false,
              navigatorKey: navigatorKey,
              navigatorObservers: [appRouteObserver],
              supportedLocales: AppLocaleUtils.supportedLocales,
              theme: FluxThemeData.standard(
                brightness: dark ? Brightness.dark : Brightness.light,
                fontFamily: previewDir.isEmpty ? null : 'MiSans',
              ),
              builder: (context, navigator) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: navigator!,
              ),
              home: FluxScaffold(
                appBar: FluxPageBar(title: const Text('Live 图片')),
                body: child,
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> capture(WidgetTester tester, String name) async {
    if (previewDir.isEmpty) return;
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(_capture),
      );
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(previewDir).create(recursive: true);
      await File('$previewDir/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  testWidgets('真实富文本入口显示 Live 封面，导出仍保留网页视频', (tester) async {
    final raw = buildLivePhotoTag(poster: _cover, video: _motion);
    final codec = SemanticComposerCodec(
      cook: cookWithNode,
      tokenize: parseWithNode,
    );
    // 使用真实 cook 导入，异步 I/O 在测试时钟外完成。
    final imported = await tester.runAsync(() => codec.import(raw));
    expect(imported!.failure, isNull);
    final controller = TextEditingController(text: raw);
    final editorKey = GlobalKey<RichComposerEditorState>();
    await pump(
      tester,
      RichComposerEditor(
        key: editorKey,
        controller: controller,
        autofocus: false,
        semanticCodec: _ImportedCodec(codec, imported.document!),
      ),
    );
    expect(find.byType(FluxdoEditor), findsOneWidget);
    expect(
      find.byType(LivePhoto),
      findsOneWidget,
      reason: '必须走编辑器真实 NodeFactory，不能落到视频占位卡',
    );
    expect(find.byType(LivePhotoPlayButton), findsOneWidget);
    final photo = tester.widget<LivePhoto>(find.byType(LivePhoto));
    expect(photo.motion, _motion);
    final photoSize = tester.getSize(find.byType(Image).first);
    expect(photoSize.width / photoSize.height, closeTo(3 / 4, .001));
    await capture(tester, 'composer');
    editorKey.currentState!.flushToController();
    expect(controller.text, contains('[wrap=live-photo]'));
    expect(controller.text, contains('<video'));
    final editor = tester.widget<FluxdoEditor>(find.byType(FluxdoEditor));
    final island = editor.state.blocks.whereType<IslandBlock>().firstWhere(
      (block) => block.node is VideoNode,
    );
    editor.contentActions!.selectObject(EditorBlockTarget(island.id));
    await tester.pump();
    await tester.pump();
    final toolbar = tester.widget<ComposerObjectToolbar>(
      find.byType(ComposerObjectToolbar),
    );
    expect(toolbar.selection.label, S.current.livePhoto_label);
    expect(toolbar.selection.primary!.label, S.current.common_preview);
    toolbar.selection.primary!.run!();
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(find.byType(LivePhotoViewerOverlay), findsOneWidget);
    await capture(tester, 'viewer');
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(LivePhotoViewerOverlay)),
    );
    await drag.moveBy(const Offset(0, 24));
    await tester.pump();
    await drag.moveBy(const Offset(0, 130));
    await tester.pump();
    await capture(tester, 'viewer-dismiss');
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(
      find.byType(FluxTextField),
      findsNothing,
      reason: 'Live 预览入口不能显示 HTML 源码编辑框',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    testWidgets('正文 Live 竖图保持比例和高度 ${dark ? '深色' : '浅色'}', (tester) async {
      final raw = buildLivePhotoTag(poster: _cover, video: _motion);
      final cooked = await tester.runAsync(() => cookWithNode(raw));
      if (previewDir.isNotEmpty && !dark) {
        await tester.runAsync(() async {
          await Directory(previewDir).create(recursive: true);
          await File('$previewDir/live.cooked.html').writeAsString(cooked!);
        });
      }
      await pump(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: FluxdoRenderCallbacks.generic(heroTagNamespace: 'live-test')
                .render(cookedHtml: cooked!),
          ),
        ),
        dark: dark,
      );
      expect(find.byType(LivePhotoPlayButton), findsOneWidget);
      final image = tester.getSize(find.byType(Image).first);
      expect(image.width / image.height, closeTo(3 / 4, 0.001));
      expect(image.height, lessThanOrEqualTo(480));
      expect(find.text('查看原图'), findsNothing);
      await capture(tester, dark ? 'post-dark' : 'post-light');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final largeText in [false, true]) {
    testWidgets('上传确认带可预览的 Live 标识，窄屏${largeText ? '大字体' : ''}不溢出', (
      tester,
    ) async {
      final sample = File(_previewImage);
      final file = previewDir.isNotEmpty && sample.existsSync()
          ? sample.absolute.path
          : File('test/fixtures/ocr/sample.png').absolute.path;
      await pump(
        tester,
        ImageUploadDialog(
          imagePath: file,
          imageName: 'live.jpg',
          motionPath: 'motion.mp4',
        ),
        width: 360,
        scale: largeText ? 2 : 1,
      );
      expect(find.text(S.current.imageUpload_confirmTitle), findsOneWidget);
      expect(find.byType(LivePhoto), findsOneWidget);
      expect(find.byType(LivePhotoPlayButton), findsOneWidget);
      expect(
        tester.widget<FluxSwitchRow>(find.byType(FluxSwitchRow)).value,
        isTrue,
      );
      expect(
        tester.getSize(find.byType(Image).first).height,
        lessThanOrEqualTo(240),
      );
      await capture(tester, largeText ? 'upload-large-text' : 'upload');
      await tester.ensureVisible(find.text(S.current.livePhoto_uploadAsLive));
      final previewRect = tester.getRect(find.byType(Image).first);
      await tester.tap(find.text(S.current.livePhoto_uploadAsLive));
      await tester.pumpAndSettle();
      expect(find.byType(LivePhotoPlayButton), findsNothing);
      expect(tester.getRect(find.byType(Image).first), previewRect);
      expect(find.text(S.current.imageUpload_confirmTitle), findsOneWidget);
      expect(find.text(S.current.livePhoto_editedStill), findsNothing);
      await capture(
        tester,
        largeText ? 'upload-still-large-text' : 'upload-still',
      );
      await tester.tap(find.text(S.current.livePhoto_uploadAsLive));
      await tester.pumpAndSettle();
      expect(find.byType(LivePhotoPlayButton), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final live in [true, false]) {
    testWidgets('上传确认${live ? '保留' : '关闭'} Live 后返回对应资源', (tester) async {
      ImageUploadResult? result;
      final file = File('test/fixtures/ocr/sample.png').absolute.path;
      await pump(
        tester,
        Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () async {
              result = await showImageUploadDialog(
                context,
                imagePath: file,
                imageName: 'live.png',
                motionPath: 'motion.mp4',
              );
            },
            child: const Text('选择图片'),
          ),
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('markdown_editor.image_upload_quality', 100);
      // 本地图片解码使用真实 I/O，先在测试时钟外等到首帧，避免加载动画
      // 让 pumpAndSettle 一直推进虚拟时间而阻塞解码回调。
      await tester.runAsync(
        () => precacheImage(
          FileImage(File(file)),
          tester.element(find.text('选择图片')),
        ),
      );
      await tester.tap(find.text('选择图片'));
      await tester.pumpAndSettle();
      expect(find.byType(FluxSpinner), findsNothing);
      if (!live) {
        await tester.tap(find.text(S.current.livePhoto_uploadAsLive));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(S.current.common_upload));
      await tester.pumpAndSettle();
      expect(result, isNotNull);
      expect(result!.path, file);
      expect(result!.originalName, 'live.png');
      expect(result!.motionPath, live ? 'motion.mp4' : isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('普通图片和仅支持静态图的入口不显示 Live 上传开关', (tester) async {
    final file = File('test/fixtures/ocr/sample.png').absolute.path;
    for (final motion in [null, 'motion.mp4']) {
      await pump(
        tester,
        ImageUploadDialog(
          imagePath: file,
          motionPath: motion,
          allowMotion: motion == null,
        ),
      );
      expect(find.byType(FluxSwitchRow), findsNothing);
      expect(find.byType(LivePhotoPlayButton), findsNothing);
      expect(find.text(S.current.livePhoto_editedStill), findsNothing);
      if (motion != null) {
        expect(find.text(S.current.livePhoto_gridStill), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    }
  });

  for (final desktop in [false, true]) {
    testWidgets('${desktop ? '桌面' : '窄屏大字体'}图片查看器的 Live 按钮不挤占原有工具', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = desktop;
      await pump(
        tester,
        const ImageViewerPage(
          imageUrl: _cover,
          enableShare: true,
          livePhotos: {_cover: LivePhotoSource.network(_motion)},
        ),
        width: desktop ? 1024 : 360,
        scale: desktop ? 1 : 2,
      );
      expect(find.byType(LivePhotoViewerOverlay), findsOneWidget);
      final button = tester.getRect(find.byType(LivePhotoPlayButton));
      expect(button.left, greaterThanOrEqualTo(0));
      expect(button.right, lessThanOrEqualTo(desktop ? 1024 : 360));
      expect(button.height, greaterThanOrEqualTo(44));
      expect(tester.takeException(), isNull);
      await capture(tester, desktop ? 'viewer-desktop' : 'viewer-large-text');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}

class _ImportedCodec extends SemanticComposerCodec {
  _ImportedCodec(this.codec, this.document);
  final SemanticComposerCodec codec;
  final SemanticNode document;
  @override
  Future<ComposerImportResult<SemanticNode>> import(
    String raw, {
    Duration timeout = const Duration(seconds: 10),
    bool guarded = true,
  }) async => ComposerImportResult.success(document);
  @override
  String export(SemanticNode tree) => codec.export(tree);
}

class _NoCurrentUser extends CurrentUserNotifier {
  @override
  Future<User?> build() async => null;
}

/// 截图用例只检查封面与控件；播放器和缓存由各自的行为测试覆盖。
class _OfflineClipCache extends LivePhotoCache {
  @override
  Future<LivePhotoResource> open(
    String url, {
    required CancelToken cancellation,
    bool prefetch = false,
  }) async => throw StateError('截图测试不下载动态片段');
}
