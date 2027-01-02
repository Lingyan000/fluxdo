import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/topic_progress_track.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/fonts/font_catalog.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/festival_calendar.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_resolver.dart';
import 'package:fluxdo/theme/theme_spec.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/common/paper_texture.dart';
import 'package:fluxdo/widgets/common/theme_decor.dart';
import 'package:fluxdo/widgets/common/theme_scene_background.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart' show TopicUnreadCount;
import 'package:fluxdo/widgets/topic/topic_card_appearance.dart';

import '../helpers/preview_fonts.dart';

final _serifPreviewFont = File(
  Platform.environment['PREVIEW_SERIF_FONT'] ??
      '/tmp/preview-fonts/SourceHanSerifSC-VF.ttf',
);

/// 界面风格效果图：THEME_PREVIEW_DIR=<目录> 时为每个主题 × 明暗导出一张
/// 「首页 / 帖子 / 设置 / 背景模糊」四联图。只用于视觉评审，平时不运行。
void main() {
  const dir = String.fromEnvironment('THEME_PREVIEW_DIR');

  // 默认导出画廊里的全部主题；THEME_PREVIEW_IDS=a,b 时只导出指定主题
  const only = String.fromEnvironment('THEME_PREVIEW_IDS');
  final wanted = only.isEmpty ? null : only.split(',').toSet();
  final ids = [
    ThemeRegistry.materialId,
    ThemeRegistry.minimalId,
    for (final f in Directory('assets/themes').listSync().whereType<File>())
      if (wanted != null || !f.uri.pathSegments.last.startsWith('festival-'))
        f.uri.pathSegments.last.replaceAll('.json', ''),
  ]..sort();
  final cases = [
    for (final id in ids)
      if (wanted == null || wanted.contains(id))
        for (final brightness in Brightness.values) (id, brightness),
  ];

  for (final (id, brightness) in cases) {
    testWidgets('效果图 $id ${brightness.name}', (tester) async {
      if (dir.isEmpty) return;
      await tester.runAsync(_loadFonts);
      ThemeRegistry.setFixed([
        for (final f in Directory('assets/themes').listSync().whereType<File>())
          ThemeSpec.fromJson(
            jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
          ),
      ]);
      // 正文字体：本机中文字体以 MiSans 字族名注册，经主题装配传入
      FontCatalog.setAll([
        // 无本地字体时直接使用已注册的系统宋体，避免测试字库先截走部分字符。
        if (_serifPreviewFont.existsSync())
          const FontEntry(
            id: 'source-han-serif',
            family: 'Source Han Serif SC',
            slot: FontSlot.body,
            name: {'zh': '思源宋体'},
            license: '',
            package: '',
            version: '',
            file: '',
            size: 0,
            sha256: '',
            tarballSize: 0,
            tarballIntegrity: '',
          ),
        const FontEntry(
          id: 'misans',
          family: 'MiSans',
          slot: FontSlot.body,
          name: {'zh': 'MiSans'},
          license: '',
          package: '',
          version: '',
          file: '',
          size: 0,
          sha256: '',
          tarballSize: 0,
          tarballIntegrity: '',
        ),
      ]);
      final spec = ThemeRegistry.byId(id);
      if (spec.group == ThemeGroup.festival) {
        FestivalCalendar.setAll(
          FestivalCalendar.parse(
            File(FestivalCalendar.assetPath).readAsStringSync(),
          ),
        );
        addTearDown(() => FestivalCalendar.setAll(const []));
      }
      final state = ThemeState(
        mode: FluxThemeMode.system,
        seedColor: FluxSwatches.blue,
        themeId: id,
        debugFestivalId: FestivalCalendar.all
            .where((f) => f.themeId == id)
            .firstOrNull
            ?.id,
        bodyFont: 'misans',
        loadedFonts: const {'misans'},
      );
      final light = brightness == Brightness.light;
      final resolved = ThemeResolver.resolve(
        spec: spec,
        mode: FluxThemeMode.system,
        black: false,
        seed: state.effectiveSeedColor,
        variant: state.schemeVariant,
      );
      final theme = buildAppTheme(
        light ? resolved.light : resolved.dark,
        light ? resolved.lightColors : resolved.darkColors,
        state.effectiveShapes,
        state,
        fullscreenSwipeBack: false,
        pageBackground: state.hasPageBackground,
        style: spec.style,
      );
      final tile = state.tiledTexture;
      final grain = tile == TextureStyle.grain;
      if (tile != null) {
        await tester.runAsync(
          () => PaperTexture.obtain(brightness, grain: grain),
        );
      }
      final scene = state.pageScene;

      tester.view.physicalSize = const Size(1710, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // 测试环境默认把阴影画成实心黑框，出图时还原成真实阴影
      debugDisableShadows = false;
      await tester.pumpWidget(
        AppWindow(
          debugShowCheckedModeBanner: false,
          // 外层是画板，每个手机模型才是独立的页面，分别从自己的顶缘起画。
          theme: theme.copyWith(
            extensions: [const AppRouteTransitions()],
          ),
          builder: (_, child) => BlurSettingsScope(
            settings: BlurSettings(shadows: spec.style.shadows),
            child: PageBackgroundScope(
              backgroundBuilder: scene != null
                  ? (_) => ThemeSceneBackground(
                      scene: scene,
                      scheme: theme.colorScheme,
                    )
                  : tile != null
                  ? (_) => PaperBackground(
                      color: theme.colorScheme.surface,
                      grain: grain,
                    )
                  : null,
              transparentContent: state.transparentContent,
              child: child!,
            ),
          ),
          home: RepaintBoundary(
            key: const ValueKey('sheet'),
            child: ColoredBox(
              color: light
                  ? const Color(0xFFE6E6E6)
                  : const Color(0xFF2A2A2A),
              child: Padding(
                padding: const EdgeInsets.all(30),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: const [
                    _Phone(child: _HomeScreen()),
                    _Phone(child: _PostScreen()),
                    _Phone(child: _SettingsScreen()),
                    _Phone(child: _BlurScreen()),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('sheet')),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/style_${id}_${brightness.name}.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
      });
      debugDisableShadows = true;
      FontCatalog.setAll(const []);
      ThemeRegistry.setFixed(const []);
    });
  }
}

Future<void> _loadFonts() async {
  await loadPreviewCjkFont();
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final bytes = file.readAsBytesSync();
    await (FontLoader(
      family,
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  }

  await load('Songti SC', '/System/Library/Fonts/Supplemental/Songti.ttc');
  // 思源宋体：本地有缓存时按「已下载」效果出图
  await load('Source Han Serif SC', _serifPreviewFont.path);
  await load('Menlo', '/System/Library/Fonts/Menlo.ttc');
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final entry in manifest) {
    final family = entry['family'] as String;
    if (!family.contains('Material')) continue;
    final loader = FontLoader(family);
    for (final font in entry['fonts'] as List) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

/// 每部手机独立铺一份与应用相同的路由背景。
class _Phone extends StatelessWidget {
  const _Phone({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 390,
      height: 820,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(36),
        border: Border.all(color: FluxSwatches.black.withValues(alpha: 0.4), width: 6),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(30),
        child: RoutePageBackground(child: child),
      ),
    );
  }
}

const _topics = [
  ('Flutter 3.47 升级后 Impeller 下的滚动掉帧排查记录', '整理了一下这次升级遇到的几个渲染问题，主要集中在列表快速滑动和图片解码……', '开发调优', Color(0xFF3AB54A), 42, 3, true),
  ('分享一个自用的 Rust 网络代理配置，开箱即用', '支持 DoH、ECH，配置文件附在楼下，有问题欢迎一起讨论。', '资源荟萃', Color(0xFF0E76BD), 18, 0, false),
  ('今天的晚霞好看吗', '下班路上随手拍的，没有调色。', '搞七捻三', Color(0xFFF7941D), 96, 12, true),
  ('求推荐适合长时间阅读的中文字体', '屏幕阅读为主，希望宋体或楷体，最好免费可商用。', '开发调优', Color(0xFF3AB54A), 27, 0, false),
];

class _HomeScreen extends StatelessWidget {
  const _HomeScreen({this.chrome = true});

  /// 是否带悬浮按钮与贴底导航；模糊预览自己画悬浮胶囊。
  final bool chrome;

  @override
  Widget build(BuildContext context) {
    final style = context.themeStyle;
    final cs = FluxTheme.of(context).colorScheme;
    return FluxDefaultTabController(
      length: 4,
      child: FluxScaffold(
        appBar: FluxPageBar(
          leading: const Icon(Symbols.menu_rounded),
          title: const Text('最新'),
          actions: const [
            Icon(Symbols.search_rounded),
            SizedBox(width: 16),
            Icon(Symbols.notifications_none_rounded),
            SizedBox(width: 16),
          ],
          bottom: const FluxTabBar(
            isScrollable: true,
            tabAlignment: FluxTabAlignment.start,
            tabs: [
              FluxTab(text: '全部'),
              FluxTab(text: '开发调优'),
              FluxTab(text: '资源荟萃'),
              FluxTab(text: '搞七捻三'),
            ],
          ),
        ),
        body: ListView(
          padding: EdgeInsets.symmetric(
            horizontal: style.surfaces == SurfaceStyle.flat ? 0 : 12,
            vertical: 8,
          ),
          children: [
            for (final (i, t) in _topics.indexed)
              switch (style.surfaces) {
                SurfaceStyle.flat => Column(
                  children: [
                    if (i > 0 && style.detail == DetailStyle.editorial)
                      CustomPaint(
                        size: const Size(double.infinity, 8),
                        painter: TopicDividerPainter(FluxDivider.listSideOf(context)),
                      )
                    else if (i > 0)
                      const FluxDivider(indent: 16, endIndent: 16),
                    _TopicRow(t),
                  ],
                ),
                SurfaceStyle.outlined || SurfaceStyle.raised => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: FluxCard(child: _TopicRow(t)),
                ),
                SurfaceStyle.filled => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: FluxCard(color: cs.surfaceContainerLow, child: _TopicRow(t)),
                ),
              },
            if (style.detail == DetailStyle.dial)
              const Center(
                child: ThemeLoadingIndicator(
                  scene: null,
                  size: 42,
                  pullProgress: .68,
                ),
              ),
          ],
        ),
        floatingActionButton: !chrome
            ? null
            : FluxFloatingButton(
                onPressed: () {},
                child: const Icon(Symbols.edit),
              ),
        bottomNavigationBar: !chrome
            ? null
            : FluxNavigationBar(
                selectedIndex: 0,
                onDestinationSelected: (_) {},
                destinations: const [
                  FluxDestination(
                    icon: Icon(Symbols.home),
                    label: '首页',
                  ),
                  FluxDestination(
                    icon: Icon(Symbols.forum),
                    label: '消息',
                  ),
                  FluxDestination(
                    icon: Icon(Symbols.explore),
                    label: '发现',
                  ),
                  FluxDestination(
                    icon: Icon(Symbols.person_outline),
                    label: '我的',
                  ),
                ],
              ),
      ),
    );
  }
}

/// 在首页列表上预览悬浮导航与提示条的背景模糊和描边。
class _BlurScreen extends StatelessWidget {
  const _BlurScreen();

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    const icons = [
      Symbols.home,
      Symbols.forum,
      Symbols.explore,
      Symbols.person_outline,
    ];
    // 叠层在 Scaffold 之外，补上 Material 提供默认文字样式
    return FluxSurface(
      kind: FluxSurfaceKind.clear,
      child: Stack(
        children: [
          const _HomeScreen(chrome: false),
          Positioned(
            left: 40,
            right: 40,
            top: 300,
            child: FluxBlurSurface(
              radius: 28,
              recipe: FluxBlurRecipe.menu,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                child: Row(
                  children: [
                    Icon(Symbols.check_circle_outline, color: cs.primary),
                    const SizedBox(width: 10),
                    Text('链接已复制', style: theme.textTheme.bodyLarge),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 48,
            right: 48,
            bottom: 16,
            height: 64,
            child: FluxBlurSurface(
              radius: 9999,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Row(
                  children: [
                    for (final (i, icon) in icons.indexed)
                      Expanded(
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            shape: const StadiumBorder(),
                            color: i == 0
                                ? cs.primary.withValues(alpha: 0.09)
                                : FluxSwatches.transparent,
                          ),
                          child: Center(
                            child: Icon(
                              icon,
                              color: i == 0 ? cs.primary : cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TopicRow extends StatelessWidget {
  const _TopicRow(this.t);
  final (String, String, String, Color, int, int, bool) t;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    final detail = context.themeStyle.detail;
    final editorial = detail == DetailStyle.editorial;
    final serif = context.themeStyle.titleFont == 'serif';
    final (title, excerpt, category, color, replies, unread, hot) = t;
    final titleStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
      height: 1.35,
    );
    return Padding(
      padding: editorial
          ? EdgeInsets.symmetric(
              horizontal: 12,
              vertical: topicVerticalPadding(true),
            )
          : const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              FluxAvatar(
                radius: 11,
                backgroundColor: color.withValues(alpha: 0.2),
                child: Text(
                  title.characters.first,
                  style: TextStyle(fontSize: 11, color: color),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Text(
                category,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              if (unread > 0 &&
                  (detail == DetailStyle.dial ||
                      detail == DetailStyle.overprint))
                TopicUnreadCount(unread)
              else if (unread > 0)
                FluxBadge(
                  label: Text('$unread'),
                  backgroundColor: cs.primary,
                  textColor: cs.onPrimary,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            title,
            style: editorial
                ? topicHeadline(
                    theme,
                    editorial: true,
                    read: false,
                    fontSize: 15,
                    color: cs.onSurface,
                  )
                : serif
                ? theme.textTheme.titleLarge?.copyWith(
                    fontSize: 17,
                    height: 1.4,
                  )
                : titleStyle,
          ),
          const SizedBox(height: 4),
          Text(
            excerpt,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '$replies 回复 · 3 分钟前${hot ? ' · 热' : ''}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _PostScreen extends StatelessWidget {
  const _PostScreen();

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    final style = context.themeStyle;
    final body = theme.textTheme.bodyLarge?.copyWith(
      height: style.bodyLineHeight ?? 1.55,
      fontSize: 15.5,
    );
    final quote = style.quote == QuoteStyle.bar
        ? Container(
            padding: const EdgeInsets.fromLTRB(12, 2, 0, 2),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: cs.primary.withValues(alpha: 0.75),
                  width: style.detail == DetailStyle.editorial ? 3 : 2,
                ),
              ),
            ),
            child: Text(
              '字体选得好，阅读体验能提升一大截。屏幕上宋体要注意字重和行高。',
              style: body?.copyWith(color: cs.onSurfaceVariant),
            ),
          )
        : Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '字体选得好，阅读体验能提升一大截。屏幕上宋体要注意字重和行高。',
              style: body?.copyWith(color: cs.onSurfaceVariant),
            ),
          );
    return FluxScaffold(
      appBar: FluxPageBar(
        leading: const Icon(Symbols.arrow_back),
        title: const Text('开发调优'),
        actions: const [Icon(Symbols.more_horiz), SizedBox(width: 16)],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        children: [
          Text(
            '求推荐适合长时间阅读的中文字体',
            style: theme.textTheme.headlineSmall?.copyWith(height: 1.35),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FluxAvatar(
                radius: 16,
                backgroundColor: cs.primaryContainer,
                child: Text('墨', style: TextStyle(color: cs.onPrimaryContainer)),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('mozi', style: theme.textTheme.titleSmall),
                  Text(
                    '2 小时前 · 一楼',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '最近长时间在屏幕上读文档，眼睛有点吃不消。想找一款适合正文的中文字体，最好是宋体或楷体风格。',
            style: body,
          ),
          const SizedBox(height: 12),
          quote,
          const SizedBox(height: 16),
          Text('目前试过的', style: theme.textTheme.titleLarge?.copyWith(fontSize: 18)),
          const SizedBox(height: 8),
          Text.rich(
            TextSpan(
              style: body,
              children: [
                const TextSpan(text: '霞鹜文楷观感最好，但字重偏细；思源宋体在小字号下更清楚。详细对比见 '),
                TextSpan(
                  text: '这篇笔记',
                  style: TextStyle(
                    color: cs.primary,
                    decoration: TextDecoration.underline,
                    decorationColor: cs.primary.withValues(alpha: 0.4),
                  ),
                ),
                const TextSpan(text: '。'),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            children: [
              FluxFilterChip(
                avatar: Icon(
                  Symbols.favorite_rounded,
                  size: 16,
                  color: theme.chipTheme.checkmarkColor,
                ),
                label: const Text('12'),
                showCheckmark: false,
                selected: true,
                onSelected: (_) {},
              ),
              FluxFilterChip(
                avatar: const Icon(Symbols.thumb_up_rounded, size: 16),
                label: const Text('3'),
                onSelected: (_) {},
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (style.detail == DetailStyle.dial)
            const SizedBox(
              height: 24,
              child: TopicProgressTrack(
                surface: TopicProgressSurface.docked,
                progress: .36,
                expansion: 1,
                startInset: 10,
                endInset: 10,
              ),
            )
          else
            const FluxDivider(),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FluxTextField(
                  decoration: FluxInputDecoration(
                    hintText: '写下你的回复…',
                    isDense: true,
                    filled: style.inputs == InputStyle.filled,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FluxButton(onPressed: () {}, child: const Text('发送')),
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingsScreen extends StatelessWidget {
  const _SettingsScreen();

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final cs = theme.colorScheme;
    Widget label(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      child: Text(
        text,
        style: theme.textTheme.labelLarge?.copyWith(color: cs.onSurfaceVariant),
      ),
    );
    return FluxScaffold(
      appBar: FluxPageBar(
        leading: const Icon(Symbols.arrow_back),
        title: const Text('设置'),
      ),
      body: ListView(
        children: [
          label('通用'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FluxListGroup(
              children: [
                FluxSwitchRow(
                  value: true,
                  onChanged: (_) {},
                  leading: const Icon(Symbols.dark_mode),
                  title: const Text('跟随系统深色模式'),
                ),
                FluxListRow(
                  leading: const Icon(Symbols.translate),
                  title: const Text('语言'),
                  trailing: Text(
                    '简体中文',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ),
                FluxSwitchRow(
                  value: false,
                  onChanged: (_) {},
                  leading: const Icon(Symbols.play_circle),
                  title: const Text('自动播放视频'),
                ),
              ],
            ),
          ),
          label('阅读'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FluxListGroup(
              children: [
                const FluxListRow(
                  leading: Icon(Symbols.format_size),
                  title: Text('正文字号'),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: FluxSlider(value: 0.45, onChanged: (_) {}),
                ),
                FluxListRow(
                  leading: const Icon(Symbols.view_agenda),
                  title: const Text('卡片密度'),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Wrap(
                      spacing: 8,
                      children: [
                        FluxChoiceChip(label: const Text('宽松'), selected: false, onSelected: (_) {}),
                        FluxChoiceChip(label: const Text('标准'), selected: true, onSelected: (_) {}),
                        FluxChoiceChip(label: const Text('紧凑'), selected: false, onSelected: (_) {}),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          label('个人资料'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const FluxTextField(
                  decoration: FluxInputDecoration(labelText: '昵称'),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: FluxButton(onPressed: () {}, child: const Text('保存')),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FluxButton(variant: FluxButtonVariant.outlined, onPressed: () {}, child: const Text('取消')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
