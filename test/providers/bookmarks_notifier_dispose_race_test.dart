import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/providers/bookmark_sync_controller.dart';
import 'package:fluxdo/providers/bookmarks_repository.dart';
import 'package:fluxdo/providers/user_content_providers.dart';
import 'package:fluxdo/storage/bookmark_cache_dao.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../storage/bookmark_hive_test_support.dart';

class _CountingSubscription<T> implements StreamSubscription<T> {
  _CountingSubscription(this._inner, this._onCancel);

  final StreamSubscription<T> _inner;
  final void Function() _onCancel;
  bool _cancelled = false;

  @override
  Future<void> cancel() {
    if (!_cancelled) {
      _cancelled = true;
      _onCancel();
    }
    return _inner.cancel();
  }

  @override
  void onData(void Function(T data)? handleData) => _inner.onData(handleData);

  @override
  void onError(Function? handleError) => _inner.onError(handleError);

  @override
  void onDone(void Function()? handleDone) => _inner.onDone(handleDone);

  @override
  void pause([Future<void>? resumeSignal]) => _inner.pause(resumeSignal);

  @override
  void resume() => _inner.resume();

  @override
  bool get isPaused => _inner.isPaused;

  @override
  Future<E> asFuture<E>([E? futureValue]) => _inner.asFuture(futureValue);
}

class _CountingBroadcastStream<T> extends Stream<T> {
  _CountingBroadcastStream(this._source);

  final Stream<T> _source;
  int listenCount = 0;
  int activeListeners = 0;

  @override
  bool get isBroadcast => true;

  @override
  StreamSubscription<T> listen(
    void Function(T event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    listenCount++;
    activeListeners++;
    final inner = _source.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
    return _CountingSubscription<T>(inner, () {
      activeListeners--;
    });
  }
}

class _TrackingBookmarksRepository extends BookmarksRepository {
  _TrackingBookmarksRepository(super.dao) {
    _countingStream = _CountingBroadcastStream<void>(super.watch());
  }

  late final _CountingBroadcastStream<void> _countingStream;
  Completer<List<int>>? idsOrderedGate;

  int get watchListenCount => _countingStream.listenCount;
  int get activeWatchListeners => _countingStream.activeListeners;

  @override
  Stream<void> watch() => _countingStream;

  @override
  Future<List<int>> idsOrderedByUpdated(String accountId) async {
    final gate = idsOrderedGate;
    if (gate != null) {
      return gate.future;
    }
    return super.idsOrderedByUpdated(accountId);
  }
}

class _StubBookmarkSyncController extends BookmarkSyncController {
  int ensureFreshnessCalls = 0;

  @override
  BookmarkSyncState build() => const BookmarkSyncState();

  @override
  Future<void> ensureFreshness({bool force = false}) async {
    ensureFreshnessCalls++;
  }
}

void main() {
  late BookmarkHiveTestSupport storage;
  late _TrackingBookmarksRepository repo;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    storage = await BookmarkHiveTestSupport.create();
    repo = _TrackingBookmarksRepository(
      BookmarkCacheDao(boxFactory: storage.openBox),
    );
  });

  tearDown(() async {
    await repo.dispose();
    await storage.dispose();
  });

  test('build 等待 currentUsernameProvider 期间被 dispose，恢复后绝不泄漏 watch 订阅', () async {
    final usernameGate = Completer<String?>();
    final syncController = _StubBookmarkSyncController();

    final container = ProviderContainer(
      overrides: [
        bookmarksRepositoryProvider.overrideWithValue(repo),
        currentUsernameProvider.overrideWith((ref) => usernameGate.future),
        bookmarkSyncControllerProvider.overrideWith(() => syncController),
      ],
    );

    final sub = container.listen<AsyncValue<List<Topic>>>(
      bookmarksProvider,
      (_, _) {},
    );
    // 让 build() 执行到 await currentUsernameProvider.future
    await Future<void>.delayed(Duration.zero);
    expect(repo.watchListenCount, 0);

    // 在 username 返回前卸载 autoDispose provider
    sub.close();
    container.dispose();

    // 随后 usernameGate 完成，旧 build 恢复后必须直接退出，绝不挂上广播流订阅
    usernameGate.complete('alice');
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(repo.watchListenCount, 0);
    expect(repo.activeWatchListeners, 0);
    expect(syncController.ensureFreshnessCalls, 0);
  });

  test('build 等待 currentUsernameProvider 期间被 invalidate 重建，旧轮次不泄漏订阅', () async {
    final gates = <Completer<String?>>[
      Completer<String?>(),
      Completer<String?>(),
    ];
    var usernameCall = 0;
    final syncController = _StubBookmarkSyncController();

    final container = ProviderContainer(
      overrides: [
        bookmarksRepositoryProvider.overrideWithValue(repo),
        currentUsernameProvider.overrideWith((ref) {
          final index =
              usernameCall < gates.length ? usernameCall++ : gates.length - 1;
          return gates[index].future;
        }),
        bookmarkSyncControllerProvider.overrideWith(() => syncController),
      ],
    );
    var disposed = false;
    addTearDown(() {
      if (!disposed) container.dispose();
    });

    final sub = container.listen<AsyncValue<List<Topic>>>(
      bookmarksProvider,
      (_, _) {},
    );
    await Future<void>.delayed(Duration.zero);

    // 第 1 轮尚未完成就触发 invalidate 重建第 2 轮
    container.invalidate(currentUsernameProvider);
    container.invalidate(bookmarksProvider);
    await Future<void>.delayed(Duration.zero);

    // 第 2 轮先完成
    gates[1].complete('alice');
    await container.read(bookmarksProvider.future);
    expect(repo.activeWatchListeners, 1);

    // 随后第 1 轮晚到，绝不能再次 listen 或覆写新订阅
    gates[0].complete('alice');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(repo.watchListenCount, 1);
    expect(repo.activeWatchListeners, 1);

    // 正常关闭后订阅归零
    sub.close();
    disposed = true;
    container.dispose();
    expect(repo.activeWatchListeners, 0);
  });

  test('build 等待 idsOrderedByUpdated 期间被 dispose，已建订阅立刻取消且不触发 ensureFreshness', () async {
    final idsGate = Completer<List<int>>();
    repo.idsOrderedGate = idsGate;
    final syncController = _StubBookmarkSyncController();

    final container = ProviderContainer(
      overrides: [
        bookmarksRepositoryProvider.overrideWithValue(repo),
        currentUsernameProvider.overrideWith((ref) async => 'alice'),
        bookmarkSyncControllerProvider.overrideWith(() => syncController),
      ],
    );

    final sub = container.listen<AsyncValue<List<Topic>>>(
      bookmarksProvider,
      (_, _) {},
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(repo.watchListenCount, 1);
    expect(repo.activeWatchListeners, 1);

    // idsOrderedByUpdated 尚未完成时 dispose，必须立即取消已挂上的 watch 订阅
    sub.close();
    container.dispose();
    expect(repo.activeWatchListeners, 0);

    idsGate.complete(const <int>[]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(repo.activeWatchListeners, 0);
    expect(syncController.ensureFreshnessCalls, 0);
  });
}
