import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/post/post_boost/boost_bubble.dart';
import 'package:fluxdo/widgets/post/post_boost/boost_list.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_action_bar.dart';
import 'package:fluxdo/widgets/post/post_item/widgets/post_footer_section/post_footer_section.dart';
import 'package:fluxdo/widgets/post/post_reply.dart';

class _Me extends CurrentUserNotifier {
  @override
  User? build() => User(id: 1, username: 'me', trustLevel: 1);
}

void main() {
  final post = Post.fromJson({
    'id': 12,
    'post_number': 2,
    'username': 'author',
    'can_boost': true,
    'boosts': [
      {
        'id': 13,
        'cooked': '<p>原来如此</p>',
        'user': {'id': 3, 'username': 'alice'},
        'user_flag_status': 0,
      },
    ],
  });
  final calls = <(Post?, String?, bool)>[];
  void reply(
    Post? target, {
    String? initialContent,
    bool forceFullEditor = false,
  }) {
    calls.add((target, initialContent, forceFullEditor));
  }

  Future<void> pumpFooter(WidgetTester tester) async {
    calls.clear();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          currentUserProvider.overrideWith(_Me.new),
          emojiGroupsProvider.overrideWith(
            (ref) => Stream.value(const <String, List<Emoji>>{}),
          ),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(
              body: PostFooterSection(
                post: post,
                topicId: 1,
                topicHasAcceptedAnswer: false,
                padding: EdgeInsets.zero,
                onReply: reply.forPost(post),
                onEdit: null,
                onShareAsImage: null,
                onRefreshPost: null,
                onJumpToPost: null,
                onSolutionChanged: null,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('回复他人的 Boost 直接打开完整编辑器，预填引用与提及并保留楼层', (tester) async {
    await pumpFooter(tester);
    await tester.tap(find.byType(BoostBubble).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.common_reply));
    await tester.pumpAndSettle();
    expect(calls, [(post, '[quote="alice"]\n原来如此\n[/quote]\n\n@alice ', true)]);
  });

  testWidgets('超长 Boost 转回复保留原文并打开完整编辑器，普通回复仍遵循偏好', (tester) async {
    await pumpFooter(tester);
    tester.widget<PostActionBar>(find.byType(PostActionBar)).onReply!();
    tester.widget<BoostList>(find.byType(BoostList)).onAddBoost!();
    await tester.pumpAndSettle();
    const text = '12345678901234567';
    await tester.enterText(find.byType(FluxTextField), text);
    await tester.pump();
    await tester.tap(
      find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is AppIcon && w.icon == AppIcons.reply,
        ),
        matching: find.byType(FluxIconButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, [(post, null, false), (post, '$text\n\n', true)]);
  });
}
