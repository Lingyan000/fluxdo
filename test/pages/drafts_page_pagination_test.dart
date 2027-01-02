import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/draft.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/pages/drafts_page.dart';
import 'package:fluxdo/providers/connectivity_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/draft_store_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart'
    show sharedPreferencesProvider;
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_draft_store.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/common/paged_list_footer.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Server extends Fake implements DiscourseService {
  final offsets = <int>[];
  final requests = <Completer<DraftListResponse>>[];
  List<int>? firstPage;

  @override
  Future<DraftListResponse> getDrafts({int offset = 0, int limit = 20}) {
    offsets.add(offset);
    final request = Completer<DraftListResponse>();
    requests.add(request);
    if (offset == 0 && firstPage != null) respond(firstPage!, more: true);
    return request.future;
  }

  void respond(List<int> ids, {bool more = false}) {
    requests.last.complete(
      DraftListResponse(
        drafts: [
          for (final id in ids)
            Draft(
              draftKey: 'topic_$id',
              data: DraftData(reply: '远端$id'),
            ),
        ],
        hasMore: more,
      ),
    );
  }
}

class _Store extends Fake implements LocalDraftStore {
  final local = <String, LocalDraftEntry>{};
  final cached = <String>[];

  @override
  Future<Map<String, LocalDraftEntry>> list(String accountId) async =>
      accountId == 'alice' ? local : {};

  @override
  Future<void> cacheRemoteDrafts(String accountId, List<Draft> drafts) async {
    cached.addAll(drafts.map((draft) => '$accountId/${draft.draftKey}'));
  }
}

ProviderContainer _container(
  _Server server,
  _Store store, {
  bool online = true,
  String Function()? username,
  SharedPreferences? preferences,
}) {
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      if (preferences != null)
        sharedPreferencesProvider.overrideWithValue(preferences),
      currentUserProvider.overrideWithBuild(
        (_, _) =>
            User(id: 1, username: username?.call() ?? 'alice', trustLevel: 2),
      ),
      discourseServiceProvider.overrideWithValue(server),
      localDraftStoreProvider.overrideWithValue(store),
      isConnectedProvider.overrideWithValue(AsyncData(online)),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('草稿分页按远端条数推进，去重并保留本地改动，重复页停止', () async {
    final server = _Server();
    final store = _Store();
    for (final id in [3, 9]) {
      store.local['topic_$id'] = LocalDraftEntry(
        data: DraftData(reply: '本地$id'),
        sequence: 1,
        updatedAt: DateTime.utc(2026),
      );
    }
    final container = _container(server, store);
    final drafts = container.listen(draftsProvider, (_, _) {});
    await container.pump();
    server.respond([1, 2], more: true);
    await container.read(draftsProvider.future);
    final notifier = container.read(draftsProvider.notifier);
    final more = notifier.loadMore();
    await notifier.loadMore();
    expect(server.offsets, [0, 2]);
    server.respond([2, 3, 4], more: true);
    await more;
    expect(
      drafts.read().requireValue.map((draft) => draft.data.reply),
      unorderedEquals(['远端1', '远端2', '本地3', '远端4', '本地9']),
    );
    final repeated = notifier.loadMore();
    expect(server.offsets, [0, 2, 5]);
    server.respond([2, 3, 4], more: true);
    await repeated;
    expect(notifier.hasMore, isFalse);
    expect(store.cached, [for (var i = 1; i <= 4; i++) 'alice/topic_$i']);
  });

  test('刷新和切换账号后忽略上一轮分页，旧内容不混入新账号缓存', () async {
    var username = 'alice';
    final server = _Server()..firstPage = [1];
    final store = _Store();
    final container = _container(server, store, username: () => username);
    final drafts = container.listen(draftsProvider, (_, _) {});
    await container.read(draftsProvider.future);
    final first = container.read(draftsProvider.notifier).loadMore();
    expect(server.offsets, [0, 1]);
    server.firstPage = [2, 3];
    await container.refresh(draftsProvider.future);
    expect(server.offsets, [0, 1, 0]);
    server.requests[1].completeError(StateError('旧请求'));
    await first;
    final next = container.read(draftsProvider.notifier).loadMore();
    expect(server.offsets, [0, 1, 0, 2]);
    username = 'bob';
    server.firstPage = [9];
    await container.refresh(currentUserProvider.future);
    await container.read(draftsProvider.future);
    server.requests[3].complete(
      const DraftListResponse(
        drafts: [
          Draft(
            draftKey: 'topic_4',
            data: DraftData(reply: '旧账号'),
          ),
        ],
      ),
    );
    await next;
    expect(server.offsets, [0, 1, 0, 2, 0]);
    expect(drafts.read().requireValue.single.data.reply, '远端9');
    expect(store.cached, [
      'alice/topic_1',
      'alice/topic_2',
      'alice/topic_3',
      'bob/topic_9',
    ]);
  });

  test('离线只读本地缓存，不发分页请求', () async {
    final server = _Server();
    final store = _Store();
    store.local['topic_7'] = LocalDraftEntry(
      data: const DraftData(reply: '离线缓存'),
      sequence: 1,
      updatedAt: DateTime.utc(2026),
      synced: true,
    );
    final container = _container(server, store, online: false);
    container.listen(draftsProvider, (_, _) {});
    final drafts = await container.read(draftsProvider.future);
    expect(drafts.single.data.reply, '离线缓存');
    expect(container.read(draftsProvider.notifier).hasMore, isFalse);
    expect(server.offsets, isEmpty);
  });

  testWidgets('首屏不足自动补页，失败保留原列表，重试后滚动到末尾加载最后一页', (tester) async {
    final server = _Server();
    SharedPreferences.setMockInitialValues({});
    final container = _container(
      server,
      _Store(),
      preferences: await SharedPreferences.getInstance(),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: const DraftsPage(),
          ),
        ),
      ),
    );
    await tester.pump();
    server.respond([1], more: true);
    await tester.pump();
    await tester.pump();
    expect(server.offsets, [0, 1]);
    server.requests.last.completeError(StateError('网络中断'));
    await tester.pumpAndSettle();
    expect(find.text('远端1'), findsOneWidget);
    await tester.tap(find.text(S.current.common_loadFailedTapRetry));
    await tester.pump();
    expect(server.offsets, [0, 1, 1]);
    server.respond([for (var i = 2; i <= 21; i++) i], more: true);
    await tester.pumpAndSettle();
    expect(server.offsets, [0, 1, 1]);
    final scroll = tester.widget<ListView>(find.byType(ListView)).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(server.offsets, [0, 1, 1, 21]);
    server.respond([]);
    await tester.pumpAndSettle();
    expect(container.read(draftsProvider).requireValue, hasLength(21));
    expect(scroll.offset, greaterThan(0));
    expect(find.byType(PagedListFooter), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
