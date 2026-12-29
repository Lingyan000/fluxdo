import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/message_bus_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/post/post_item/post_item.dart';
import 'package:fluxdo/widgets/post/post_typography.dart';
import 'package:fluxdo/widgets/post/small_action_item.dart' show PostTypes;
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopMessageBusInit extends MessageBusInitNotifier {
  @override
  void build() {}
}

void main() {
  testWidgets('按扣除内边距后的容器宽度分档，同档变化复用正文子树', (tester) async {
    final width = ValueNotifier(591.0);
    addTearDown(width.dispose);
    var builds = 0;
    late FluxdoTypographyTier tier;
    final content = Builder(
      builder: (context) {
        builds++;
        tier = FluxdoTypographyScope.maybeOf(context)!.tier;
        return const SizedBox(height: 20);
      },
    );

    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final scope = PostTypographyScope(
      maxWidth: 800,
      horizontalInsets: 32,
      child: content,
    );
    await tester.pumpWidget(
      AppWindow(
        home: Center(
          child: ValueListenableBuilder<double>(
            valueListenable: width,
            child: scope,
            builder: (_, value, child) => SizedBox(width: value, child: child),
          ),
        ),
      ),
    );

    expect(tier, FluxdoTypographyTier.compact);
    width.value = 592;
    await tester.pump();
    expect(tier, FluxdoTypographyTier.regular);
    final regularBuilds = builds;
    width.value = 791;
    await tester.pump();
    expect(tier, FluxdoTypographyTier.regular);
    expect(builds, regularBuilds);
    width.value = 792;
    await tester.pump();
    expect(tier, FluxdoTypographyTier.expanded);
    width.value = 920;
    await tester.pump();
    expect(tester.getSize(find.byWidget(scope)).width, 920);
  });

  testWidgets('字号缩放与行高按覆盖顺序生效，正文使用零字距和均分行高', (tester) async {
    final theme = FluxThemeData.standard(
      extensions: const [ThemeStyle(bodyLineHeight: 1.8)],
      textTheme: FluxTypeScale(
        bodyMedium: FluxThemeData.standard().textTheme.bodyMedium!.copyWith(
          leadingDistribution: TextLeadingDistribution.proportional,
        ),
      ),
    );
    expect(theme.textTheme.bodyMedium!.letterSpacing, 0.25);
    late TextStyle scoped;
    late TextStyle overridden;
    await tester.pumpWidget(
      AppWindow(
        theme: theme,
        home: FluxdoTypographyScope(
          spec: FluxdoTypographySpec.regular,
          child: Builder(
            builder: (context) {
              scoped = PostTypography.resolveBodyStyle(
                context,
                contentFontScale: 1.2,
              );
              overridden = PostTypography.resolveBodyStyle(
                context,
                contentFontScale: 1.0,
                lineHeightOverride: 2.0,
                spec: FluxdoTypographySpec.compact,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    expect(scoped.fontSize, closeTo(18.6, 0.001));
    expect(scoped.height, 1.8);
    expect(scoped.letterSpacing, 0.0);
    expect(scoped.leadingDistribution, TextLeadingDistribution.even);
    expect(overridden.fontSize, 15.0);
    expect(overridden.height, 2.0);
  });

  testWidgets('600dp 列表内普通短帖选 regular，问答与版务短帖按缩窄后正文宽选 compact', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocaleSettings.setLocaleRawSync('zh');
    tester.view.physicalSize = const Size(600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Post makePost(int id, {int postType = PostTypes.regular}) => Post.fromJson({
      'id': id,
      'name': 'User',
      'username': 'user',
      'avatar_template': '',
      'cooked': '<p>Post body $id</p>',
      'post_number': id,
      'post_type': postType,
      'updated_at': '2026-01-01T00:00:00.000Z',
      'created_at': '2026-01-01T00:00:00.000Z',
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          messageBusInitProvider.overrideWith(_NoopMessageBusInit.new),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: FluxScaffold(
              body: PostTypographyScope(
                horizontalInsets: 32,
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      PostItem(
                        key: const Key('normal'),
                        post: makePost(1),
                        topicId: 100,
                      ),
                      PostItem(
                        key: const Key('voting'),
                        post: makePost(2),
                        topicId: 100,
                        isPostVotingTopic: true,
                      ),
                      PostItem(
                        key: const Key('moderator'),
                        post: makePost(3, postType: PostTypes.moderatorAction),
                        topicId: 100,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    double fontSizeIn(String key) => tester
        .widget<FluxdoRender>(
          find.descendant(
            of: find.byKey(Key(key)),
            matching: find.byType(FluxdoRender),
          ),
        )
        .baseTextStyle!
        .fontSize!;

    expect(fontSizeIn('normal'), FluxdoTypographySpec.regular.baseFontSize);
    expect(fontSizeIn('voting'), FluxdoTypographySpec.compact.baseFontSize);
    expect(fontSizeIn('moderator'), FluxdoTypographySpec.compact.baseFontSize);
  });
}
