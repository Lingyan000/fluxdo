import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/connect_stats.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/directory_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MutableCurrentUser extends CurrentUserNotifier {
  _MutableCurrentUser(this._initial);
  final User? _initial;

  @override
  User? build() => _initial;

  void emitUser(User? user) {
    state = AsyncValue.data(user);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ConnectStatsNotifier', () {
    test('同用户名更新不同 User 实例不会触发并发重复请求', () async {
      SharedPreferences.setMockInitialValues({});
      var fetchCount = 0;
      final completer = Completer<ConnectStats?>();
      late _MutableCurrentUser userNotifier;

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          currentUserProvider.overrideWith(() {
            userNotifier = _MutableCurrentUser(
              User(id: 1, username: 'alice', trustLevel: 2),
            );
            return userNotifier;
          }),
          connectStatsFetcherProvider.overrideWithValue((_) {
            fetchCount++;
            return completer.future;
          }),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(connectStatsProvider, (_, _) {});
      addTearDown(sub.close);

      // 等待 build 越过 SharedPreferences.getInstance() 发起第 1 次请求
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(fetchCount, 1);

      // 模拟冷启动 /u/alice.json 刷新生成全新 User 实例（同 username）
      userNotifier.emitUser(
        User(id: 1, username: 'alice', name: 'Alice', trustLevel: 3),
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(fetchCount, 1);

      completer.complete(const ConnectStats(daysVisited: 50));
      final result = await container.read(connectStatsProvider.future);
      expect(result?.daysVisited, 50);
      expect(fetchCount, 1);
    });

    test('build 在途期间调用 refresh 复用单飞请求不重复发包', () async {
      SharedPreferences.setMockInitialValues({});
      var fetchCount = 0;
      final completer = Completer<ConnectStats?>();

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          currentUserProvider.overrideWith(
            () => _MutableCurrentUser(
              User(id: 1, username: 'alice', trustLevel: 2),
            ),
          ),
          connectStatsFetcherProvider.overrideWithValue((_) {
            fetchCount++;
            return completer.future;
          }),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(connectStatsProvider, (_, _) {});
      addTearDown(sub.close);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(fetchCount, 1);

      final refreshFuture = container
          .read(connectStatsProvider.notifier)
          .refresh();
      await Future<void>.delayed(Duration.zero);
      expect(fetchCount, 1);

      completer.complete(const ConnectStats(daysVisited: 77));
      await refreshFuture;
      expect(container.read(connectStatsProvider).value?.daysVisited, 77);
      expect(fetchCount, 1);
    });

    test('invalidate 时通过 CancelToken 取消旧的在途请求', () async {
      SharedPreferences.setMockInitialValues({});
      final tokens = <CancelToken>[];
      final completers = <Completer<ConnectStats?>>[];

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          currentUserProvider.overrideWith(
            () => _MutableCurrentUser(
              User(id: 1, username: 'alice', trustLevel: 2),
            ),
          ),
          connectStatsFetcherProvider.overrideWithValue((token) {
            tokens.add(token);
            final c = Completer<ConnectStats?>();
            completers.add(c);
            return c.future;
          }),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(connectStatsProvider, (_, _) {});
      addTearDown(sub.close);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(tokens.length, 1);
      expect(tokens.first.isCancelled, isFalse);

      container.invalidate(connectStatsProvider);
      expect(tokens.first.isCancelled, isTrue);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(tokens.length, 2);
      expect(tokens.last.isCancelled, isFalse);

      completers.last.complete(const ConnectStats(daysVisited: 88));
      expect(
        (await container.read(connectStatsProvider.future))?.daysVisited,
        88,
      );
    });

    test('命中本地缓存时先展示缓存，网络成功后更新并回写缓存', () async {
      const cached = ConnectStats(daysVisited: 40, postsRead: 1000);
      SharedPreferences.setMockInitialValues({
        'connect_stats_cache': jsonEncode(cached.toCacheJson()),
        'connect_stats_cache_username': 'alice',
      });
      final completer = Completer<ConnectStats?>();

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          currentUserProvider.overrideWith(
            () => _MutableCurrentUser(
              User(id: 1, username: 'alice', trustLevel: 2),
            ),
          ),
          connectStatsFetcherProvider.overrideWithValue((_) => completer.future),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(connectStatsProvider, (_, _) {});
      addTearDown(sub.close);

      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // 网络尚未返回时已可读到缓存值
      expect(container.read(connectStatsProvider).value?.daysVisited, 40);
      expect(container.read(connectStatsProvider).value?.postsRead, 1000);

      completer.complete(const ConnectStats(daysVisited: 42, postsRead: 1200));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final fresh = container.read(connectStatsProvider).value;
      expect(fresh?.daysVisited, 42);
      expect(fresh?.postsRead, 1200);

      final prefs = await SharedPreferences.getInstance();
      final saved = ConnectStats.fromCacheJson(
        jsonDecode(prefs.getString('connect_stats_cache')!)
            as Map<String, dynamic>,
      );
      expect(saved.daysVisited, 42);
      expect(prefs.getString('connect_stats_cache_username'), 'alice');
    });

    test('网络失败时回退本地缓存；切换账号时清除旧用户缓存', () async {
      const cached = ConnectStats(daysVisited: 33);
      SharedPreferences.setMockInitialValues({
        'connect_stats_cache': jsonEncode(cached.toCacheJson()),
        'connect_stats_cache_username': 'alice',
      });
      late _MutableCurrentUser userNotifier;
      var shouldFail = true;

      final container = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          currentUserProvider.overrideWith(() {
            userNotifier = _MutableCurrentUser(
              User(id: 1, username: 'alice', trustLevel: 2),
            );
            return userNotifier;
          }),
          connectStatsFetcherProvider.overrideWithValue((_) async {
            if (shouldFail) throw Exception('network error');
            return const ConnectStats(daysVisited: 9);
          }),
        ],
      );
      addTearDown(container.dispose);

      // alice 网络失败 → 兜底返回缓存
      final fallback = await container.read(connectStatsProvider.future);
      expect(fallback?.daysVisited, 33);

      // 切到 bob 且网络失败 → 清掉 alice 缓存，不把 alice 的数据漏给 bob
      userNotifier.emitUser(User(id: 2, username: 'bob', trustLevel: 1));
      await expectLater(
        container.read(connectStatsProvider.future),
        throwsException,
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('connect_stats_cache'), isNull);

      // 网络恢复后显式 refresh 写入 bob 数据
      shouldFail = false;
      await container.read(connectStatsProvider.notifier).refresh();
      expect(container.read(connectStatsProvider).value?.daysVisited, 9);
      expect(prefs.getString('connect_stats_cache_username'), 'bob');

      // clearCache 清空本地缓存
      await container.read(connectStatsProvider.notifier).clearCache();
      expect(prefs.getString('connect_stats_cache'), isNull);
      expect(prefs.getString('connect_stats_cache_username'), isNull);
    });
  });

  group('createConnectStatsFetcher 资源释放', () {
    test('请求成功结束后在 finally 中调用 dio.close(force: false)', () async {
      const validHtml = '''
<div class="dash-body">
  <main class="page-content">
    <div class="card empty-state">
      <h2 class="card-title">信任级别 3 的要求</h2>
    </div>
  </main>
</div>
''';
      final adapter = _ConnectStatsTestAdapter(
        (options) async => ResponseBody.fromString(validHtml, 200),
      );
      final fetcher = createConnectStatsFetcher(
        dioFactory: () => Dio()..httpClientAdapter = adapter,
      );

      final stats = await fetcher(CancelToken());

      expect(stats, isNotNull);
      expect(adapter.closeCalls, 1);
      expect(adapter.lastCloseForce, isFalse);
    });

    test('请求失败或取消时仍在 finally 中调用 dio.close(force: false)', () async {
      final adapter = _ConnectStatsTestAdapter((options) async {
        throw DioException.requestCancelled(
          requestOptions: options,
          reason: 'cancelled',
        );
      });
      final fetcher = createConnectStatsFetcher(
        dioFactory: () => Dio()..httpClientAdapter = adapter,
      );

      await expectLater(fetcher(CancelToken()), throwsA(isA<DioException>()));

      expect(adapter.closeCalls, 1);
      expect(adapter.lastCloseForce, isFalse);
    });
  });
}

class _ConnectStatsTestAdapter implements HttpClientAdapter {
  _ConnectStatsTestAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;
  int closeCalls = 0;
  bool? lastCloseForce;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => _handler(options);

  @override
  void close({bool force = false}) {
    closeCalls++;
    lastCloseForce = force;
  }
}
