import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ai_model_manager/ai_model_manager.dart'
    show AiChatMessage, ChatRole;
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/app_theme.dart' show AppThemeBridge;
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/common/image_capture_scope.dart';
import 'package:fluxdo/widgets/share/ai_share_image_preview.dart';
import 'package:fluxdo/widgets/share/share_image_art.dart';
import 'package:fluxdo/widgets/share/share_image_preview.dart';
import 'package:fluxdo/widgets/share/share_image_widget.dart';
import 'package:fluxdo/widgets/share/share_post_selection.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:image/image.dart' as img;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/svg_test_server.dart';

Post post(int number, {String? html, bool hidden = false}) => Post.fromJson({
  'id': 1000 + number,
  'post_number': number,
  'post_type': 1,
  'username': 'author$number',
  'avatar_template': '',
  'created_at': '2026-10-07T09:30:00Z',
  'cooked': html ?? '<p>这是第 $number 楼的正文。</p>',
  'hidden': hidden,
});

TopicDetail detail(List<Post> posts, {List<int>? ids}) => TopicDetail(
  id: 42,
  title: '分享多层讨论',
  slug: 'long-' * 60,
  postsCount: ids?.length ?? posts.length,
  postStream: PostStream(
    posts: posts,
    stream: ids ?? posts.map((p) => p.id).toList(),
  ),
  categoryId: 1,
  closed: false,
  archived: false,
);

Future<SharedPreferences> _open(
  WidgetTester tester,
  TopicDetail topic, {
  Size size = const Size(390, 780),
  Brightness brightness = Brightness.light,
  bool settle = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  LocaleSettings.setLocaleSync(AppLocale.zh);
  SharedPreferences.setMockInitialValues({
    'pref_dialog_blur': false,
    'pref_blocked_usernames': <String>['Author5'],
  });
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          theme: FluxThemeData.standard(brightness: brightness),
          home: Builder(
            builder: (context) => FluxScaffold(
              body: Center(
                child: FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => ShareImagePreview.show(
                    context,
                    topic,
                    posts: topic.postStream.posts,
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }
  return prefs;
}

void main() {
  ShareImageWidget poster(WidgetTester tester) =>
      tester.widget(find.byType(ShareImageWidget));

  test('图片分享 · 选中的楼层按真实楼号排列，换页保留，更新正文并移除屏蔽和隐藏的楼层', () {
    final selection = SharePostSelection();
    addTearDown(selection.dispose);
    final replies = [post(62), post(1), post(43), post(5)];
    for (final post in replies) {
      selection.toggle(post);
    }
    expect(selection.snapshot().map((p) => p.postNumber), [1, 5, 43, 62]);
    selection.refresh(
      [post(62, html: '新正文'), post(43, hidden: true)],
      {'author5'},
    );
    expect(selection.snapshot().map((p) => p.postNumber), [1, 62]);
    expect(selection.snapshot().last.cooked, '新正文');
    selection.refresh([post(62, html: '树形新正文').copyWith(version: 3)], {});
    selection.refresh([post(62, html: '普通列表旧版本')], {});
    expect(selection.snapshot().last.cooked, '树形新正文');
    selection.toggle(post(62));
    expect(selection.snapshot().single.postNumber, 1);
    selection.clear();
    expect(selection.posts, isEmpty);
  });

  Future<void> select(WidgetTester tester, ShareImageLayout layout) async {
    final tile = find.byKey(ValueKey(layout));
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(poster(tester).layout, layout);
  }

  test('图片分享 · 票根的圆纹在单行、多行标题和缩略图里都保持正圆', () async {
    final colors = SharePosterColors(
      ShareImageLayout.ticket,
      ShareImageTheme.light,
    );
    for (final size in const [Size(375, 116), Size(375, 215), Size(72, 31)]) {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(2);
      ShareCoverPainter(
        colors,
        miniature: size.width == 72,
      ).paint(canvas, size);
      final picture = recorder.endRecording();
      addTearDown(picture.dispose);
      final image = await picture.toImage(
        (size.width * 2).round(),
        (size.height * 2).round(),
      );
      addTearDown(image.dispose);
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;

      // 以右侧圆孔内的一点为起点，向四周找第一条印花线，直接比较成图直径。
      int edge(int dx, int dy) {
        var x = (image.width * .88).round();
        var y = image.height ~/ 2;
        for (
          var i = 0;
          x >= 0 && x < image.width && y >= 0 && y < image.height;
          i++
        ) {
          if (pixels.getUint8((y * image.width + x) * 4 + 3) > 0) return i;
          x += dx;
          y += dy;
        }
        fail('$size 的圆孔被裁切');
      }

      final horizontal = edge(-1, 0) + edge(1, 0);
      final vertical = edge(0, -1) + edge(0, 1);
      expect(horizontal, greaterThan(0));
      expect(vertical, closeTo(horizontal, 2), reason: '$size 的印花被拉伸');
    }
  });

  for (final ai in [false, true]) {
    testWidgets('图片分享 · ${ai ? 'AI' : '帖子'}正文保留应用图标和独立的海报配色', (tester) async {
      LocaleSettings.setLocaleSync(AppLocale.zh);
      SharedPreferences.setMockInitialValues({
        'pref_share_image_theme_index': ShareImageTheme.dark.index,
      });
      final prefs = await SharedPreferences.getInstance();
      final icons = FluxdoRenderIcons(
        builder: (glyph, {size, color}) => AppIcon(
          AppIcons.boxChecked,
          key: ValueKey(glyph),
          size: size,
          color: color,
        ),
      );
      final topic = detail([
        post(1, html: '<blockquote><p>[!todo] 待办<br>内容</p></blockquote>'),
      ]);
      final preview = ai
          ? AiShareImagePreview(
              topicTitle: topic.title,
              topicId: topic.id,
              messages: [
                AiChatMessage(
                  id: '1',
                  role: ChatRole.assistant,
                  content: '> [!todo] 待办\n>\n> 内容',
                  createdAt: DateTime.utc(2026),
                ),
              ],
            )
          : ShareImagePreview(detail: topic, posts: topic.postStream.posts);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: TranslationProvider(
            child: AppWindow(
              builder: (context, child) => AppThemeBridge(child: child!),
              navigatorKey: navigatorKey,
              theme: FluxThemeData.standard(
                extensions: [
                  icons,
                  const FluxdoRenderStyle(quoteBackground: false),
                ],
              ),
              home: FluxScaffold(body: preview),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final todo = find.byKey(const ValueKey(FluxdoRenderGlyph.todo));
      expect(todo, findsOneWidget);
      final theme = FluxTheme.of(tester.element(todo));
      expect(theme.brightness, Brightness.dark);
      expect(theme.extension<FluxdoRenderIcons>(), same(icons));
      expect(theme.extension<FluxdoRenderStyle>(), isNull);
    });
  }

  testWidgets('图片分享 · 山岚和星轨插画留在页眉，长标题独占整行并紧接作者', (tester) async {
    const title = '开源项目与使用经验分享\n长标题第二行\n长标题第三行\n长标题第四行';
    await _open(tester, detail([post(1)]).copyWith(title: title));
    final art = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is ShareCoverPainter,
    );
    for (final layout in [ShareImageLayout.mountain, ShareImageLayout.orbit]) {
      await select(tester, layout);
      final header = tester.getRect(art);
      final heading = tester.getRect(find.text(title));
      expect(header.bottom, lessThanOrEqualTo(heading.top));
      expect(heading.width, greaterThan(header.width * .8));
      expect(heading.height, greaterThan(header.height));
      expect(
        tester.getTopLeft(find.text('author1')).dy - heading.bottom,
        inInclusiveRange(0, 60),
      );
    }
  });

  testWidgets('图片分享 · 宽屏十种样式共享同一张海报，切换全图时不改变导出尺寸和楼层', (tester) async {
    await _open(
      tester,
      detail([post(4), post(8), post(87)]),
      size: const Size(900, 640),
    );
    expect(find.text('https://linux.do/t/42/4'), findsOneWidget);
    expect(ShareImageLayout.values, hasLength(10));
    expect(find.text('保存'), findsOneWidget);
    expect(find.bySemanticsLabel('分享图片'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byType(FluxActionButtonGroup)).dx,
      greaterThan(tester.getCenter(find.byType(ShareImageWidget)).dx),
    );
    expect(tester.getSize(find.byType(QrImageView)).width, 72);
    for (final layout in ShareImageLayout.values) {
      await select(tester, layout);
      expect(find.byType(FluxdoRender), findsNWidgets(3));
      expect(tester.takeException(), isNull);
    }
    final key = poster(tester).repaintBoundaryKey;
    final size = tester.getSize(find.byKey(key));
    await tester.tap(find.byTooltip('查看全图'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(key)), size);
    expect(tester.getRect(find.byKey(key)).bottom, lessThan(640));
    await tester.tap(find.byTooltip('适应宽度'));
    await tester.pumpAndSettle();
    expect(poster(tester).posts.map((p) => p.postNumber), [4, 8, 87]);
  });

  testWidgets('图片分享 · 长图缩略预览可点到指定段落，切回全图再返回时保持位置', (tester) async {
    await _open(tester, detail([for (var i = 1; i <= 24; i++) post(i)]));
    final target = find.byType(FluxdoRender).at(17);
    final key = poster(tester).repaintBoundaryKey;
    final original = tester.getSize(find.byKey(key));
    expect(tester.getSize(find.byType(QrImageView)).width, greaterThan(72));
    expect(tester.getCenter(target).dy, greaterThan(780));
    await tester.tap(find.byTooltip('查看全图'));
    await tester.pumpAndSettle();
    final full = tester.getCenter(find.byKey(key));
    await tester.tapAt(tester.getCenter(target));
    await tester.pumpAndSettle();
    expect(find.byTooltip('查看全图'), findsOneWidget);
    expect(tester.getCenter(target).dy, closeTo(full.dy, 10));
    final focused = tester.getCenter(target);
    await tester.tap(find.byTooltip('查看全图'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('适应宽度'));
    await tester.pumpAndSettle();
    expect(tester.getCenter(target).dy, closeTo(focused.dy, .5));
    expect(tester.getSize(find.byKey(key)), original);
  });

  testWidgets('图片分享 · 对话样式缺少用户 ID 时按用户名区分两侧，同一作者留在同侧', (tester) async {
    await _open(
      tester,
      detail([post(1), post(2), post(3).copyWith(username: 'author1')]),
    );
    await select(tester, ShareImageLayout.chat);
    final bodies = find.byType(FluxdoRender);
    final first = tester.getTopLeft(bodies.at(0)).dx;
    expect(tester.getTopLeft(bodies.at(1)).dx, lessThan(first));
    expect(tester.getTopLeft(bodies.at(2)).dx, closeTo(first, .01));
  });

  testWidgets('图片分享 · 窄屏深色下切换版式和颜色，保留正文和成图宽度，宽表不需要横滑', (tester) async {
    final wide =
        '<table><tr>${'<th>列标题</th>' * 7}</tr><tr>${'<td>表格内容</td>' * 7}</tr></table>';
    final prefs = await _open(
      tester,
      detail([post(1, html: wide)]),
      brightness: Brightness.dark,
      size: const Size(320, 568),
    );
    final original = tester.widget<FluxdoRender>(find.byType(FluxdoRender));
    for (final layout in ShareImageLayout.values) {
      await select(tester, layout);
      final key = poster(tester).repaintBoundaryKey;
      expect(tester.getSize(find.byKey(key)).width, 375);
      expect(
        tester.widget<FluxdoRender>(find.byType(FluxdoRender)),
        same(original),
      );
      expect(find.byType(Table).evaluate().length, greaterThan(1));
      expect(
        tester
            .stateList<ScrollableState>(
              find.descendant(
                of: find.byType(ShareImageWidget),
                matching: find.byType(Scrollable),
              ),
            )
            .where((s) => s.position.axis == Axis.horizontal),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.text('配色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    expect(poster(tester).shareTheme, ShareImageTheme.dark);
    expect(
      prefs.getInt('pref_share_image_theme_index'),
      ShareImageTheme.dark.index,
    );
    await tester.tap(find.text('样式'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('全部样式'));
    await tester.pumpAndSettle();
    await select(tester, ShareImageLayout.journal);
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(ShareImagePreview))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(poster(tester).layout, ShareImageLayout.journal);
    expect(poster(tester).shareTheme, ShareImageTheme.dark);
  });

  testWidgets('图片分享 · 未滚到的轮播图片也参与等待，超时先询问，允许取消生成', (tester) async {
    final server = SvgTestServer()
      ..gate = Completer<void>()
      ..bytes = img.encodePng(img.Image(width: 20, height: 10))
      ..headers = {
        'content-type': ['image/png'],
      };
    final root = await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('fluxdo-capture-');
      await server.install(root);
      return root;
    });
    Future<void> flushUntil(bool Function() ready) async {
      for (var i = 0; i < 200 && !ready(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(ready(), isTrue);
    }

    try {
      const carousel =
          '<div class="d-image-grid d-image-grid--carousel" data-mode="carousel">'
          '<img width="640" height="320" src="https://images.example.org/1.png">'
          '<img width="640" height="320" src="https://images.example.org/2.png"></div>';
      await _open(
        tester,
        detail([post(1, html: '${'<p>屏幕外的图</p>' * 28}$carousel')]),
        settle: false,
      );
      final images = find.descendant(
        of: find.byType(ShareImageWidget),
        matching: find.byType(Image),
      );
      expect(images, findsNWidgets(2));
      expect(tester.getTopLeft(images.first).dy, greaterThan(780));
      await tester.tap(find.bySemanticsLabel('分享图片'));
      await tester.pump();
      final exports = find.byType(FluxActionButtonGroup);
      expect(exports, findsOneWidget);
      expect(
        tester.widget<FluxActionButtonGroup>(exports).children,
        everyElement(
          isA<FluxButton>().having((b) => b.onPressed, '导出中禁用', isNull),
        ),
      );
      await tester.pump(const Duration(seconds: 9));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('部分图片未加载'), findsOneWidget);
      await tester.tap(find.text('返回'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(FluxAlertDialog), findsNothing);
      expect(
        tester.widget<FluxActionButtonGroup>(exports).children,
        everyElement(
          isA<FluxButton>().having((b) => b.onPressed, '取消后恢复', isNotNull),
        ),
      );
      final scope = tester.widget<ImageCaptureScope>(
        find.byType(ImageCaptureScope),
      );
      bool? done;
      scope.controller.waitForPaint().then((value) => done = value);
      await tester.pump();
      expect(done, isNull);
      server.gate!.complete();
      await flushUntil(() => done != null);
      expect(done, isTrue);
      expect(server.requests, hasLength(2));
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox());
      // 下载、写盘在虚拟时钟内发起，销毁时钟前让后续回调跑完。
      var stopped = false;
      server.uninstall().then((_) => stopped = true);
      await flushUntil(() => stopped);
      await tester.runAsync(() => root!.delete(recursive: true));
    }
  });

  testWidgets('图片分享 · 截图仅等卡片内占位，连续换图后等到实际帧末，失败与超时不会静默成功', (tester) async {
    final controller = ImageCaptureController();
    Future<void> show(int id, {bool failed = false}) => tester.pumpWidget(
      ImageCaptureScope(
        controller: controller,
        child: Builder(
          key: ValueKey(id),
          builder: (context) {
            if (id == 0) return const SizedBox();
            return ImageCaptureScope.placeholder(
              context,
              const SizedBox(),
              failed: failed,
            );
          },
        ),
      ),
    );
    await show(1);
    bool? ready;
    controller.waitForPaint().then((value) => ready = value);
    await tester.pump();
    await show(2);
    await tester.pump();
    expect(ready, isNull);
    await show(0);
    await tester.pump();
    expect(ready, isTrue);
    await show(3, failed: true);
    controller.waitForPaint().then((value) => ready = value);
    await tester.pump();
    expect(ready, isFalse);
    await show(4);
    ready = null;
    controller
        .waitForPaint(timeout: const Duration(seconds: 1))
        .then((value) => ready = value);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(ready, isFalse);
  });
}
