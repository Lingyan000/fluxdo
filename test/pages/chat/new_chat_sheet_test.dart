import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/chat/chat_channel.dart';
import 'package:fluxdo/models/mention_user.dart';
import 'package:fluxdo/pages/chat/new_chat_sheet.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

class _Directory extends Fake implements DiscourseService {
  final queries = <String>[];
  final requests = <Completer<MentionSearchResult>>[];
  final submitted = <List<String>>[];
  final chats = <Completer<ChatChannel>>[];
  final additions = <Completer<void>>[];

  @override
  Future<ChatChannel> createDirectMessageChannel({
    required List<String> targetUsernames,
    String? name,
    bool upsert = false,
  }) {
    expect(upsert, isTrue);
    submitted.add(targetUsernames);
    chats.add(Completer<ChatChannel>());
    return chats.last.future;
  }

  @override
  Future<void> addChatChannelMembers(int channelId, List<String> usernames) {
    expect(channelId, 42);
    submitted.add(usernames);
    additions.add(Completer<void>());
    return additions.last.future;
  }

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
  void Function(ChatChannel?)? onChat,
  void Function(bool?)? onAdded,
  String? peer,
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
  final context = tester.element(find.byKey(home));
  if (onChat != null) {
    unawaited(showNewChatSheet(context, existingPeer: peer).then(onChat));
  } else if (onAdded != null) {
    unawaited(showAddChatMembersSheet(context, 42).then(onAdded));
  } else {
    final result = showUserPickerSheet(
      context,
      title: S.current.chat_newChat,
      confirmLabel: (count) => count > 1
          ? S.current.chat_createGroup(count)
          : S.current.chat_startChat,
    );
    if (onResult != null) unawaited(result.then(onResult));
  }
  await tester.pumpAndSettle();
  return api;
}

void main() {
  final field = find.byType(EditableText);
  const delay = Duration(milliseconds: 300);
  const channel = ChatChannel(id: 42, chatableType: 'DirectMessage');

  Future<void> pick(WidgetTester tester, _Directory api, String user) async {
    await tester.enterText(field, user);
    await tester.pump(delay);
    api.requests.last.complete(_matches(user));
    await tester.pumpAndSettle();
    await tester.tap(find.text(user).last);
    await tester.pumpAndSettle();
  }

  testWidgets('创建失败保留搜索与多选，键盘上方可重试，成功后只返回一次', (tester) async {
    final results = <ChatChannel?>[];
    final api = await _open(tester, onChat: results.add);
    await pick(tester, api, 'alice');
    await pick(tester, api, 'bob');
    final create = find.text(S.current.chat_createGroup(2));
    await tester.tap(create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(api.submitted.single, ['alice', 'bob']);
    expect(find.text(S.current.chat_creating), findsOneWidget);
    expect(tester.widget<EditableText>(field).readOnly, isTrue);
    await tester.tap(find.text('bob').last);
    await tester.pump();
    api.chats.single.completeError(Exception('private server error'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(results, isEmpty);
    expect(find.textContaining('private server error'), findsNothing);
    expect(find.text(S.current.chat_createGroupFailed), findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, 'bob');
    expect(find.byType(FluxInputChip), findsNWidgets(2));
    final retry = find.text(S.current.chat_retryCreate);
    expect(tester.getBottomRight(retry).dy, lessThan(460));
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(api.submitted.last, ['alice', 'bob']);
    expect(api.chats, hasLength(2));
    api.chats.last.complete(channel);
    await tester.pumpAndSettle();
    expect(results, [channel]);
    expect(find.byType(FluxInputChip), findsNothing);
  });

  testWidgets('私聊超时重新选择后清除错误，返回后迟到的成功不能关闭其他页面', (tester) async {
    final results = <ChatChannel?>[];
    final api = await _open(tester, onChat: results.add);
    await pick(tester, api, 'alice');
    await tester.tap(find.text(S.current.chat_startChat));
    await tester.pump();
    api.chats.single.completeError(TimeoutException('detail'));
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_selectionTimeout), findsOneWidget);
    await pick(tester, api, 'bob');
    expect(find.text(S.current.chat_retryCreate), findsNothing);
    await tester.tap(find.text(S.current.chat_createGroup(2)));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(results, [null]);
    api.chats.last.complete(channel);
    await tester.pumpAndSettle();
    expect(results, [null]);
    expect(find.byKey(const ValueKey('home')), findsOneWidget);
  });

  testWidgets('新建聊天的请求完成时，若已打开其他页面就不再触发跳转', (tester) async {
    final results = <ChatChannel?>[];
    final api = await _open(tester, onChat: results.add);
    await pick(tester, api, 'alice');
    await tester.tap(find.text(S.current.chat_startChat));
    await tester.pump();
    final page = InteractionPageRoute<void>(
      builder: (_) => const Center(child: Text('新页面')),
    );
    unawaited(navigatorKey.currentState!.push(page));
    await tester.pumpAndSettle();
    api.chats.single.complete(channel);
    await tester.pumpAndSettle();
    expect(results, [null]);
    expect(page.isCurrent, isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home')), findsOneWidget);
    expect(find.byType(FluxInputChip), findsNothing);
  });

  testWidgets('从私聊建群时原会话成员不会漏掉或者重复选择', (tester) async {
    final results = <ChatChannel?>[];
    final api = await _open(tester, onChat: results.add, peer: 'alice');
    await tester.enterText(field, 'ali');
    await tester.pump(delay);
    api.requests.single.complete(_matches('alice'));
    await tester.pumpAndSettle();
    expect(find.text('alice'), findsNothing);
    await pick(tester, api, 'bob');
    await tester.tap(find.text(S.current.chat_createGroup(2)));
    await tester.pump();
    expect(api.submitted.single, ['alice', 'bob']);
    api.chats.single.complete(channel);
    await tester.pumpAndSettle();
    expect(results, [channel]);
  });

  testWidgets('添加成员失败后保留人选，重试不会新建聊天', (tester) async {
    final results = <bool?>[];
    final api = await _open(tester, onAdded: results.add);
    tester.view.physicalSize = const Size(320, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    await pick(tester, api, 'alice');
    await tester.tap(find.text(S.current.chat_addMembersConfirm(1)));
    await tester.pump();
    api.additions.single.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.text(S.current.chat_addMembersFailed), findsOneWidget);
    expect(
      tester.getBottomRight(find.text(S.current.common_retry)).dy,
      lessThan(340),
    );
    await tester.tap(find.text(S.current.common_retry));
    await tester.pump();
    api.additions.last.complete();
    await tester.pumpAndSettle();
    expect(api.chats, isEmpty);
    expect(api.submitted, [
      ['alice'],
      ['alice'],
    ]);
    expect(results, [true]);
  });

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
