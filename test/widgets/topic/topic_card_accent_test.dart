import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/common/relative_time_text.dart';
import 'package:fluxdo/widgets/topic/topic_card.dart';
import 'package:fluxdo/widgets/topic/topic_card_layout.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _topic = Topic(
  id: 1,
  title: '测试话题',
  slug: 'topic',
  postsCount: 6,
  replyCount: 5,
  views: 10,
  likeCount: 1,
  categoryId: '1',
  lastPosterUsername: 'alice',
  unread: 3,
);

FluxThemeData _theme({
  Brightness brightness = Brightness.dark,
  bool split = true,
  DetailStyle detail = DetailStyle.plain,
}) {
  final scheme = brightness == Brightness.dark
      ? FluxPalette.dark
      : FluxPalette.light;
  return FluxThemeData.standard(
    colorScheme: scheme,
    extensions: [
      ThemeStyle(detail: detail),
      FluxEmphasis(
        accent: scheme.primary,
        selected: scheme.primary,
        link: split ? scheme.onSurface : scheme.primary,
      ),
    ],
  );
}

void main() {
  tearDown(TopicCardLayout.evictAll);

  testWidgets('深色强调文字提亮时，只有实际显示未读数字的行才弱化时间', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    Future<Color?> timeColor(
      FluxThemeData theme,
      Topic topic, {
      bool message = false,
      bool trailing = false,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: AppWindow(
            theme: theme,
            themeAnimationDuration: Duration.zero,
            home: Center(
              child: TopicCard(
                topic: topic,
                categoryMap: const {},
                messageStyle: message,
                titleTrailing: trailing
                    ? const SizedBox.square(dimension: 12)
                    : null,
              ),
            ),
          ),
        ),
      );
      return tester
          .widget<RelativeTimeText>(find.byType(RelativeTimeText))
          .style
          ?.color;
    }

    final theme = _theme();
    final muted = theme.colorScheme.onSurfaceVariant;
    expect(theme.colors.link, isNot(theme.colorScheme.primary));
    for (final message in [false, true]) {
      expect(
        await timeColor(theme, _topic, message: message),
        muted.withValues(alpha: .8),
      );
      expect(find.byType(TopicUnreadCount), findsOneWidget);
      expect(
        await timeColor(
          theme,
          _topic.copyWith(unread: 0, unseen: true),
          message: message,
        ),
        theme.colors.link,
      );
      expect(find.byType(TopicUnreadCount), findsNothing);
    }
    expect(await timeColor(theme, _topic, trailing: true), theme.colors.link);
    expect(find.byType(TopicUnreadCount), findsNothing);
    expect(
      await timeColor(theme, _topic.copyWith(unread: 0, lastReadPostNumber: 6)),
      muted.withValues(alpha: .6),
    );
    for (final other in [
      _theme(split: false),
      _theme(brightness: Brightness.light),
    ]) {
      expect(await timeColor(other, _topic), other.colors.link);
    }
  });

  testWidgets('普通和紧凑未读数保留实底色对，刻度数字使用文字强调色', (tester) async {
    for (final dial in [false, true]) {
      final theme = _theme(detail: dial ? DetailStyle.dial : DetailStyle.plain);
      for (final compact in [false, true]) {
        await tester.pumpWidget(
          AppWindow(
            theme: theme,
            themeAnimationDuration: Duration.zero,
            home: Center(child: TopicUnreadCount(3, compact: compact)),
          ),
        );
        expect(
          tester.widget<Text>(find.text('3')).style?.color,
          dial
              ? theme.colors.link
              : compact
              ? theme.colorScheme.onPrimaryContainer
              : theme.colorScheme.onPrimary,
        );
      }
    }
  });

  test('自绘卡仅切换文字强调色也会刷新缓存，未读徽章底色和行高不变', () {
    final plain = _theme(split: false);
    final split = _theme();
    TopicCardLayout layout(FluxThemeData theme) => TopicCardLayout.obtain(
      identity: 'topic:accent',
      topic: _topic,
      width: 360,
      theme: theme,
      category: null,
      emojiUrlOf: (_) => '',
    );
    final before = layout(plain);
    final height = before.cardHeight;
    final after = layout(split);
    expect(after, isNot(same(before)));
    expect(after.cardHeight, height);
    expect(after.extraFills.single.$2, split.colorScheme.primary);
    expect(layout(split), same(after));
  });
}
