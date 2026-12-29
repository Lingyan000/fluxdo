import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/cloud_bookmark_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/utils/export_utils.dart';
import 'package:fluxdo/widgets/share/export_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('导出范围和格式独立选择，缩窄后仍按当前选择显示导出限制', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(460, 900);
    addTearDown(tester.view.reset);
    LocaleSettings.setLocaleSync(AppLocale.zh);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final ids = List.generate(ExportUtils.maxMarkdownPosts + 1, (i) => i + 1);
    final detail = TopicDetail(
      id: 42,
      title: '讨论',
      slug: 'topic',
      postsCount: ids.length,
      postStream: PostStream(posts: const [], stream: ids),
      categoryId: 1,
      closed: false,
      archived: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUsernameProvider.overrideWith((ref) async => null),
          cloudBookmarksProvider.overrideWithBuild(
            (_, _) => const CloudBookmarkStoreState(),
          ),
        ],
        child: TranslationProvider(
          child: AppWindow(
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(body: ExportSheet(detail: detail)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scope = find.byType(FluxSegmentedControl<ExportScope>);
    final format = find.byType(FluxSegmentedControl<ExportFormat>);
    final l10n = tester.element(scope).l10n;
    final limit = find.text(
      l10n.export_markdownLimit(ExportUtils.maxMarkdownPosts),
    );
    expect(limit, findsNothing);
    expect(find.byType(FluxDropdown<ExportFormat>), findsNothing);
    await tester.tap(find.text(l10n.common_all));
    await tester.pumpAndSettle();
    expect(limit, findsOneWidget);
    await tester.tap(find.text(ExportFormat.html.displayName));
    await tester.pumpAndSettle();
    expect(limit, findsNothing);
    tester.view.physicalSize = const Size(280, 900);
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxSegmentedControl<ExportFormat>>(format).selected,
      ExportFormat.html,
    );
    expect(
      tester.widget<FluxSegmentedControl<ExportScope>>(scope).selected,
      ExportScope.allPosts,
    );
    final dropdown = find.byType(FluxDropdown<ExportFormat>);
    expect(dropdown, findsOneWidget);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(ExportFormat.markdown.displayName));
    await tester.pumpAndSettle();
    expect(limit, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
