import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/notion_settings_page.dart';
import 'package:fluxdo/pages/webdav_bookmark_settings_page.dart';
import 'package:fluxdo/providers/cloud_bookmark_providers.dart';
import 'package:fluxdo/providers/sticker_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/notion/notion_config.dart';
import 'package:fluxdo/services/sticker_market_service.dart';
import 'package:fluxdo/services/webdav/webdav_client.dart';
import 'package:fluxdo/services/webdav/webdav_config.dart';
import 'package:fluxdo/settings/definitions/preferences_defs.dart';
import 'package:fluxdo/settings/settings_renderer.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/settings/settings_connection_button.dart';
import 'package:fluxdo/widgets/settings/settings_presentation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Market extends Fake implements StickerMarketService {
  @override
  String baseUrl = 'https://stickers.example.org';
  final writes = <String>[];

  @override
  Future<void> setBaseUrl(String url) async {
    writes.add(url);
    baseUrl = url;
  }

  @override
  Future<void> resetBaseUrl() =>
      setBaseUrl(StickerMarketService.defaultBaseUrl);
}

class _Config extends WebDavConfigNotifier {
  final writes = <WebDavConfig>[];

  @override
  WebDavConfig build() => const WebDavConfig();

  @override
  Future<void> ensureLoaded() async {}

  @override
  Future<void> update(WebDavConfig config) async {
    writes.add(config);
    state = config;
  }
}

class _Client extends Fake implements WebDavClient {
  final requests = <Completer<void>>[];

  @override
  Future<void> testConnection() {
    final request = Completer<void>();
    requests.add(request);
    return request.future;
  }

  @override
  Future<void> ensureDirectory(List<String> pathSegments) async {}
}

Future<void> _show(
  WidgetTester tester,
  Widget page, {
  _Config? config,
  _Market? market,
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 780);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await NotionConfigRepository(prefs).write(
    'tester',
    const NotionConfig(
      integrationToken: 'original',
      databaseId: '1234567890abcdef1234567890abcdef',
    ),
  );
  LocaleSettings.setLocale(AppLocale.zh);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        if (market != null)
          stickerMarketServiceProvider.overrideWithValue(market),
        currentUsernameProvider.overrideWith((ref) async => 'tester'),
        if (config != null) webDavConfigProvider.overrideWith(() => config),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: page,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    '表情包来源桌面原位编辑、手机使用弹框，重置和取消不写入，保存后显示新地址',
    (tester) async {
      final market = _Market();
      final desktop = defaultTargetPlatform == TargetPlatform.windows;
      await _show(
        tester,
        FluxScaffold(
          body: Builder(
            builder: (context) {
              final source = buildPreferencesGroups(context)
                  .expand((g) => g.items)
                  .singleWhere((m) => m.id == 'stickerSource');
              return Center(child: SettingsRenderer(model: source));
            },
          ),
        ),
        market: market,
      );
      final title = find.text(S.current.preferences_stickerSource);
      final field = find.byType(EditableText);
      await _tap(tester, title);
      expect(
        find.byType(FluxAlertDialog),
        desktop ? findsNothing : findsOneWidget,
      );
      await _tap(tester, find.text(S.current.common_restoreDefault));
      expect(
        tester.widget<EditableText>(field).controller.text,
        StickerMarketService.defaultBaseUrl,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(market.writes, isEmpty);
      await _tap(tester, title);
      expect(
        tester.widget<EditableText>(field).controller.text,
        market.baseUrl,
      );
      await tester.enterText(field, 'invalid');
      final submit = find.text(
        desktop ? S.current.common_save : S.current.common_confirm,
      );
      await _tap(tester, submit);
      expect(find.text(S.current.editor_invalidLinkUrl), findsOneWidget);
      expect(market.writes, isEmpty);
      const url = 'https://other.example.org';
      await tester.enterText(field, ' $url/ ');
      await _tap(tester, submit);
      expect(market.writes, [url]);
      expect(field, findsNothing);
      await _tap(tester, title);
      expect(tester.widget<EditableText>(field).controller.text, url);
      await _tap(tester, find.text(S.current.common_restoreDefault));
      await _tap(tester, submit);
      expect(market.writes, [url, StickerMarketService.defaultBaseUrl]);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );

  testWidgets('桌面 WebDAV 表单限宽，Tab 和 Shift+Tab 顺序切换并保留输入', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    await _show(tester, const WebDavBookmarkSettingsPage(), config: _Config());
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    final form = tester.getRect(find.byType(Form));
    expect(form.width, SettingsPresentation.maxContentWidth);
    expect(form.center.dx, 640);
    final fields = find.byType(EditableText);
    EditableText field(int i) => tester.widget<EditableText>(fields.at(i));
    const url = 'https://dav.example.org/';
    await tester.enterText(fields.first, url);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(field(1).focusNode.hasFocus, isTrue);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(field(0).focusNode.hasFocus, isTrue);
    expect(field(0).controller.text, url);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('Notion 修改配置清空令牌后切换显隐不会回填，校验失败保留编辑区', (tester) async {
    await _show(tester, const NotionSettingsPage());
    final l = S.current;
    await _tap(tester, find.text(l.notion_editConfig));
    final token = find.byType(EditableText).first;
    final database = find.byType(EditableText).last;
    await tester.enterText(token, '');
    expect(tester.widget<EditableText>(token).obscureText, isTrue);
    await _tap(
      tester,
      find.descendant(
        of: find.byType(FluxTextFormField).first,
        matching: find.byType(FluxIconButton),
      ),
    );
    expect(tester.widget<EditableText>(token).obscureText, isFalse);
    expect(find.text(l.notion_disconnect), findsOneWidget);
    expect(tester.widget<EditableText>(token).controller.text, isEmpty);
    await tester.enterText(database, 'invalid');
    await _tap(tester, find.byType(SettingsConnectionButton));
    expect(find.text(l.notion_tokenRequired), findsOneWidget);
    expect(find.text(l.notion_invalidId), findsOneWidget);
    expect(find.text(l.notion_configured), findsNothing);
    expect(tester.widget<EditableText>(database).controller.text, 'invalid');
    expect(tester.takeException(), isNull);
  });

  testWidgets('WebDAV 校验展示在输入框下，修改后清除对应错误', (tester) async {
    await _show(tester, const WebDavBookmarkSettingsPage(), config: _Config());
    final l = S.current;
    await tester.enterText(find.byType(EditableText).first, 'ftp://host');
    await _tap(tester, find.byType(SettingsConnectionButton));
    expect(find.text(l.bookmarkSync_webdavInvalidUrl), findsOneWidget);
    expect(find.text(l.settings_requiredField), findsNWidgets(2));
    await tester.enterText(find.byType(EditableText).first, 'https://host/');
    await tester.pumpAndSettle();
    expect(find.text(l.bookmarkSync_webdavInvalidUrl), findsNothing);
    expect(find.text(l.settings_requiredField), findsNWidgets(2));
  });

  testWidgets('WebDAV 401 只在密码下提示，改用户名后清除，403 保留独立错误', (tester) async {
    final client = _Client();
    await _show(
      tester,
      WebDavBookmarkSettingsPage(createClient: (_) => client),
      config: _Config(),
    );
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(0), 'https://host/');
    await tester.enterText(fields.at(1), 'user');
    await tester.enterText(fields.at(2), 'password');
    final submit = find.byType(SettingsConnectionButton);
    final message = find.text(S.current.login_invalidCredentials);
    for (final status in [401, 403]) {
      tester.widget<SettingsConnectionButton>(submit).onPressed!();
      await tester.pump();
      client.requests.last.completeError(
        WebDavException('认证失败', statusCode: status),
      );
      await tester.pumpAndSettle();
      if (status == 401) {
        expect(message, findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(FluxTextFormField).at(2),
            matching: message,
          ),
          findsOneWidget,
        );
        expect(find.byType(SettingsConnectionError), findsNothing);
        await tester.enterText(fields.at(1), 'another');
        await tester.pumpAndSettle();
        expect(message, findsNothing);
      } else {
        expect(message, findsNothing);
        expect(find.byType(SettingsConnectionError), findsOneWidget);
      }
      expect(
        tester.widget<EditableText>(fields.at(2)).controller.text,
        'password',
      );
    }
  });

  testWidgets('WebDAV 窄屏大字下测试期间锁定草稿和重复提交，失败后原位重试', (tester) async {
    final client = _Client();
    final config = _Config();
    await _show(
      tester,
      WebDavBookmarkSettingsPage(createClient: (_) => client),
      config: config,
      scale: 2,
    );
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(0), 'https://host/');
    await tester.enterText(fields.at(1), 'user');
    await tester.enterText(fields.at(2), 'password');
    await tester.enterText(fields.at(3), '/articles');
    final submit = find.byType(SettingsConnectionButton);
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    final size = tester.getSize(submit);
    final callback = tester.widget<SettingsConnectionButton>(submit).onPressed!;
    callback();
    callback();
    await tester.pump();
    expect(client.requests, hasLength(1));
    expect(tester.widget<SettingsConnectionButton>(submit).testing, isTrue);
    expect(tester.getSize(submit), size);
    expect(
      tester
          .widgetList<FluxTextFormField>(find.byType(FluxTextFormField))
          .every((field) => !field.enabled),
      isTrue,
    );
    client.requests.first.completeError(const WebDavException('失败'));
    await tester.pumpAndSettle();
    expect(config.writes, isEmpty);
    expect(find.byType(SettingsConnectionError), findsOneWidget);
    expect(
      tester.widget<EditableText>(fields.last).controller.text,
      '/articles',
    );
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    await tester.tap(submit);
    await tester.pump();
    expect(client.requests, hasLength(2));
    client.requests.last.complete();
    await tester.pumpAndSettle();
    expect(config.writes.single.remotePath, '/articles');
    expect(tester.widget<SettingsConnectionButton>(submit).saved, isTrue);
    expect(tester.getSize(submit), size);
    expect(find.byType(SettingsConnectionError), findsNothing);
    await tester.enterText(fields.last, '/changed');
    await tester.pump();
    expect(tester.widget<SettingsConnectionButton>(submit).saved, isFalse);
    expect(tester.takeException(), isNull);
  });
}
