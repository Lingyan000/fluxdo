import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/mention_user.dart';
import 'package:fluxdo/widgets/mention/mention_autocomplete.dart';
import 'package:fluxdo/widgets/mention/mention_candidate_list.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

void main() {
  for (final scale in [1.0, 2.0]) {
    testWidgets('提及候选按实际行高滚动，循环选择与立即关闭 scale=$scale', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 360,
                  child: MentionAutocomplete(
                    controller: controller,
                    focusNode: focus,
                    debounceMs: 10,
                    dataSource: (_) async => MentionSearchResult(
                      users: [
                        for (var i = 0; i < 12; i++)
                          MentionUser(
                            username: 'user_$i',
                            name: i.isEven ? '社区用户 $i' : null,
                          ),
                      ],
                      groups: const [
                        MentionGroup(name: 'staff', fullName: '社区团队'),
                      ],
                    ),
                    child: TextField(
                      controller: controller,
                      focusNode: focus,
                      maxLines: 3,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), '@');
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      final list = find.byType(MentionCandidateList);
      final scrollable = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scrollable).position;

      void expectVisible(String text) {
        final row = find
            .ancestor(of: find.text(text), matching: find.byType(InkWell))
            .first;
        final rect = tester.getRect(row);
        final viewport = tester.getRect(list);
        expect(rect.top, greaterThanOrEqualTo(viewport.top - 0.1));
        expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + 0.1));
      }

      expect(position.pixels, 0);
      // 连续向下会遇到部分可见和完全不可见的两种候选。
      for (var i = 1; i < 13; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expectVisible(i == 12 ? '@staff' : '@user_$i');
      }
      expect(position.pixels, greaterThan(0));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expectVisible('@user_0');
      expect(position.pixels, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expectVisible('@staff');
      for (var i = 11; i >= 0; i--) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expectVisible('@user_$i');
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(controller.text, '@user_0 ');
      expect(list, findsNothing);

      await tester.enterText(find.byType(TextField), '@s');
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      // 关闭后的同一帧也可能收到紧接着的按键，快捷键尚未重建。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(list, findsNothing);
      // 关闭后方向键应交回输入框。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      focus.dispose();
      controller.dispose();
    });
  }

  group('matchMentionTrigger 昵称与边界匹配', () {
    test('支持空查询、ASCII 用户名、点号与中文昵称', () {
      final empty = matchMentionTrigger('@');
      expect(empty, isNotNull);
      expect(empty!.start, 0);
      expect(empty.query, '');

      final cn = matchMentionTrigger('你好 @张三');
      expect(cn, isNotNull);
      expect(cn!.start, 3);
      expect(cn.query, '张三');

      final cnPunct = matchMentionTrigger('请查看，@技术支持');
      expect(cnPunct, isNotNull);
      expect(cnPunct!.start, 4);
      expect(cnPunct.query, '技术支持');

      final dotted = matchMentionTrigger('(@alice.wu_1');
      expect(dotted, isNotNull);
      expect(dotted!.start, 1);
      expect(dotted.query, 'alice.wu_1');
    });

    test('邮箱或紧邻字母数字不误触发', () {
      expect(matchMentionTrigger('foo@bar'), isNull);
      expect(matchMentionTrigger('a.b@example.com'), isNull);
      expect(matchMentionTrigger('中文@张三'), isNull);
    });

    test('支持活跃会话内单个空格昵称并拦截双空格与换行', () {
      expect(matchMentionTrigger('@John Doe'), isNull);

      final trailing = matchMentionTrigger('@John ', allowSingleSpace: true);
      expect(trailing, isNotNull);
      expect(trailing!.trailingSpace, isTrue);

      final spaced = matchMentionTrigger('@John Doe', allowSingleSpace: true);
      expect(spaced, isNotNull);
      expect(spaced!.start, 0);
      expect(spaced.query, 'John Doe');
      expect(spaced.trailingSpace, isFalse);

      expect(matchMentionTrigger('@ ', allowSingleSpace: true), isNull);
      expect(matchMentionTrigger('@John  Doe', allowSingleSpace: true), isNull);
      expect(matchMentionTrigger('@a b c', allowSingleSpace: true), isNull);
      expect(matchMentionTrigger('@John\nDoe', allowSingleSpace: true), isNull);
    });
  });

  testWidgets('源码模式支持中文昵称、含空格昵称，且选完后继续打字不误触发', (tester) async {
    final controller = TextEditingController();
    final focus = FocusNode();
    final queriedTerms = <String>[];

    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: MentionAutocomplete(
                  controller: controller,
                  focusNode: focus,
                  debounceMs: 10,
                  dataSource: (term) async {
                    queriedTerms.add(term);
                    return const MentionSearchResult(
                      users: [
                        MentionUser(username: 'zhangsan', name: '张三'),
                        MentionUser(username: 'johndoe', name: 'John Doe'),
                      ],
                      groups: [
                        MentionGroup(name: 'staff', fullName: '社区团队'),
                      ],
                    );
                  },
                  child: TextField(
                    controller: controller,
                    focusNode: focus,
                    maxLines: 3,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    // 1. 中文昵称触发搜索
    await tester.enterText(find.byType(TextField), '@张三');
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(queriedTerms, contains('张三'));
    expect(find.text('@zhangsan'), findsOneWidget);

    // 2. 选中后插入 @zhangsan + 空格，再继续打字「你好」不应重新触发搜索
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(controller.text, '@zhangsan ');
    queriedTerms.clear();

    await tester.enterText(find.byType(TextField), '@zhangsan 你好');
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(queriedTerms, isEmpty);
    expect(find.byType(MentionCandidateList), findsNothing);

    // 3. 活跃会话内输入带空格昵称 @John → @John  → @John D
    await tester.enterText(find.byType(TextField), '@John');
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(queriedTerms.last, 'John');

    await tester.enterText(find.byType(TextField), '@John ');
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.byType(MentionCandidateList), findsNothing);

    await tester.enterText(find.byType(TextField), '@John D');
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pumpAndSettle();
    expect(queriedTerms.last, 'John D');
    expect(find.text('@johndoe'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    focus.dispose();
    controller.dispose();
  });
}
