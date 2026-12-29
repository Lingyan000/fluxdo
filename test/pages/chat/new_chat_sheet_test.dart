import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/mention_user.dart';
import 'package:fluxdo/pages/chat/new_chat_sheet.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

class _Directory extends Fake implements DiscourseService {
  final queries = <String>[];
  final requests = <Completer<MentionSearchResult>>[];

  @override
  Future<MentionSearchResult> searchUsers({
    required String term,
    int? topicId,
    int? categoryId,
    bool includeGroups = true,
    bool includeMessageableGroups = false,
    bool throwOnError = false,
    int limit = 6,
  }) {
    expect(includeGroups, isFalse);
    expect(throwOnError, isTrue);
    expect(limit, 10);
    queries.add(term);
    final request = Completer<MentionSearchResult>();
    requests.add(request);
    return request.future;
  }
}

MentionSearchResult _matches([String? name]) => MentionSearchResult(
  users: [if (name != null) MentionUser(username: name)],
  groups: const [],
);

Future<_Directory> _open(
  WidgetTester tester, {
  void Function(List<MentionUser>?)? onResult,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 760);
  addTearDown(tester.view.reset);
  final api = _Directory();
  const home = ValueKey('home');
  await tester.pumpWidget(
    ProviderScope(
      overrides: [discourseServiceProvider.overrideWithValue(api)],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const SizedBox.expand(key: home),
        ),
      ),
    ),
  );
  final result = showUserPickerSheet(
    tester.element(find.byKey(home)),
    title: S.current.chat_newChat,
    confirmLabel: (count) => count > 1
        ? S.current.chat_createGroup(count)
        : S.current.chat_startChat,
  );
  if (onResult != null) unawaited(result.then(onResult));
  await tester.pumpAndSettle();
  return api;
}

void main() {
  final field = find.byType(EditableText);
  const delay = Duration(milliseconds: 300);

  testWidgets('空输入不提示，搜索无匹配时显示用户名建议，不显示重试', (tester) async {
    final api = await _open(tester);
    expect(find.byType(FluxEmptyState), findsNothing);
    await tester.enterText(field, 'm');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(field, 'mori');
    await tester.pump(delay);
    expect(api.queries, ['mori']);
    expect(find.byType(FluxSpinner), findsOneWidget);
    api.requests.single.complete(_matches());
    await tester.pumpAndSettle();
    expect(find.text(S.current.mention_noUserFound), findsOneWidget);
    expect(find.text(S.current.chat_userSearchNoMatchHint), findsOneWidget);
    expect(find.text(S.current.common_retry), findsNothing);
    await tester.enterText(field, '   ');
    await tester.pumpAndSettle();
    expect(api.requests, hasLength(1));
    expect(find.byType(FluxEmptyState), findsNothing);
  });

  testWidgets('搜索失败保留输入与已选用户，原地重试后可添加第二人并确认', (tester) async {
    List<MentionUser>? selected;
    final api = await _open(tester, onResult: (users) => selected = users);
    await tester.enterText(field, 'ali');
    await tester.pump(delay);
    api.requests.single.complete(_matches('alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('alice'));
    await tester.pumpAndSettle();
    await tester.enterText(field, '  bo ');
    await tester.pump(delay);
    api.requests.last.completeError(Exception('网络错误'));
    await tester.pumpAndSettle();
    expect(find.text(S.current.common_checkNetworkRetry), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(find.text('alice'), findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, '  bo ');
    expect(find.text(S.current.chat_userSearchFailed), findsOneWidget);
    expect(find.text(S.current.mention_noUserFound), findsNothing);
    final retry = find.widgetWithText(FluxButton, S.current.common_retry);
    final keyboardTop =
        tester.view.physicalSize.height - tester.view.viewInsets.bottom;
    expect(tester.getBottomRight(retry).dy, lessThan(keyboardTop));
    await tester.tap(retry);
    await tester.pump();
    expect(api.queries, ['ali', 'bo', 'bo']);
    api.requests.last.complete(_matches('bob'));
    await tester.pumpAndSettle();
    expect(find.byType(FluxEmptyState), findsNothing);
    await tester.tap(find.text('bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.chat_createGroup(2)));
    await tester.pumpAndSettle();
    expect(selected?.map((u) => u.username), ['alice', 'bob']);
  });

  testWidgets('清空和重搜同一关键词时，迟到的结果与异常都不能覆盖新状态', (tester) async {
    final api = await _open(tester);
    await tester.enterText(field, 'mori');
    await tester.pump(delay);
    await tester.enterText(field, '');
    await tester.pump();
    expect(find.byType(FluxSpinner), findsNothing);
    await tester.enterText(field, 'mori');
    api.requests.first.complete(_matches('old'));
    await tester.pump();
    expect(find.text('old'), findsNothing);
    await tester.pump(delay);
    await tester.enterText(field, 'sun');
    await tester.pump(delay);
    expect(api.queries, ['mori', 'mori', 'sun']);
    api.requests.last.complete(_matches('sunny'));
    await tester.pumpAndSettle();
    api.requests[1].completeError(Exception('网络错误'));
    await tester.pumpAndSettle();
    expect(find.text('sunny'), findsOneWidget);
    expect(find.byType(FluxEmptyState), findsNothing);
    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    expect(find.text('sunny'), findsNothing);
  });
}
