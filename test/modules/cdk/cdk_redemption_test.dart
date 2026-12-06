import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/cdk_user_info.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/modules/cdk/models/cdk_models.dart';
import 'package:fluxdo/modules/cdk/providers/cdk_providers.dart';
import 'package:fluxdo/modules/cdk/services/cdk_client.dart';
import 'package:fluxdo/modules/cdk/services/cdk_redemption.dart';
import 'package:fluxdo/modules/metaverse/builtin/linux_do_balance_services.dart';
import 'package:fluxdo/providers/cdk_providers.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/cdk_oauth_service.dart';
import 'package:fluxdo/services/network/exceptions/oauth_exception.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cdk_fixture.dart';

class _LoggedInUser extends CurrentUserNotifier {
  @override
  User? build() => User(id: 1, username: 'alice', trustLevel: 3);

  void emitProfileRefresh(User updated) {
    state = AsyncValue.data(updated);
  }

  void beginAsyncProfileRefresh() {
    // ignore: invalid_use_of_internal_member
    state = const AsyncLoading<User?>().copyWithPrevious(state);
  }
}

class _FakeCdkOAuthService extends CdkOAuthService {
  _FakeCdkOAuthService(this.loader) : super(dio: Dio());
  final Future<CdkUserInfo?> Function(String? expectedUsername) loader;
  int calls = 0;

  @override
  Future<CdkUserInfo?> getUserInfo({String? expectedUsername}) {
    calls++;
    return loader(expectedUsername);
  }

  @override
  Future<void> logout() async {}

  @override
  void cancelPendingRequests() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late CdkFixture api;
  late CdkRedemption flow;
  setUp(() {
    api = CdkFixture();
    flow = CdkRedemption(api.client, 'project-1');
  });
  tearDown(() {
    flow.dispose();
    api.client.dispose();
  });

  test('未验证不能领取，免费领取只提交一次且无支付请求', () async {
    await flow.load();
    await flow.receive('');
    expect(api.requests.where((r) => r.method == 'POST'), isEmpty);
    await flow.receive('fixture-token');
    await flow.receive('fixture-token');
    expect(api.verificationCount, 1);
    expect(flow.delivered, isTrue);
    final writes = api.requests.where((r) => r.method == 'POST').toList();
    expect(writes, hasLength(1));
    expect(writes.single.data, {'captcha_token': 'fixture-token'});
    expect(writes.single.headers['Origin'], CdkClient.origin);
    expect(writes.single.extra['skipRedirect'], isTrue);
  });
  test('付费领取仅建单，LDC 支付提交后等待 CDK 实际交付', () async {
    api.paid = true;
    await flow.load();
    await flow.receive('fixture-token');
    expect(flow.payment!.reference, 'CDK20260101');
    expect(flow.delivered, isFalse);
    flow.markPaymentSubmitted();
    await flow.load();
    expect(flow.delivered, isFalse);
    expect(flow.canReceive, isFalse);
    api.received = true;
    await flow.load();
    expect(flow.delivered, isTrue);
    expect(flow.payment, isNull);
  });
  test('库存为零时仍恢复原待付款单，不再次提交领取', () async {
    api.paid = true;
    api.stock = 0;
    api.hasPending = true;
    await flow.load();
    expect(flow.payment, isNotNull);
    expect(flow.canReceive, isFalse);
    expect(api.requests.every((r) => r.method == 'GET'), isTrue);
  });
  test('领取超时不重放，刷新未确认时仍阻止第二次领取', () async {
    await flow.load();
    api.timeout = true;
    await flow.receive('fixture-token');
    expect(flow.uncertain, isTrue);
    await flow.load();
    await flow.receive('fixture-token-2');
    expect(api.requests.where((r) => r.method == 'POST'), hasLength(1));
    api.received = true;
    await flow.load();
    expect(flow.delivered, isTrue);
    expect(flow.uncertain, isFalse);
  });
  test('并发领取和账号变更不多次提交，旧账号结果不返回', () async {
    await flow.load();
    api.hold = Completer();
    api.entered = Completer();
    final first = flow.receive('fixture-token');
    await api.entered!.future;
    await flow.receive('fixture-token');
    api.active = false;
    api.hold!.complete();
    await first;
    expect(flow.content, isNull);
    expect(flow.error, isA<StateError>());
    expect(api.requests.where((r) => r.method == 'POST'), hasLength(1));
  });
  test('401 保留重新授权语义，资格拒绝显示服务端原因', () async {
    api.status = 401;
    await expectLater(
      api.client.project('project-1'),
      throwsA(isA<OAuthExpiredException>()),
    );
    api.status = 403;
    api.errorMessage = '信任等级不足';
    await expectLater(
      api.client.project('project-1'),
      throwsA(
        isA<CdkApiException>().having((e) => e.message, 'reason', '信任等级不足'),
      ),
    );
  });
  test('列表真实分页，历史搜索与趋势参数传入服务端', () async {
    expect((await api.client.projects()).items, hasLength(20));
    expect((await api.client.projects(page: 2, tag: '工具')).items, hasLength(1));
    expect(api.requests.last.queryParameters, {
      'current': 2,
      'size': 20,
      'tags': '工具',
    });
    await api.client.receipts(search: 'creator');
    expect(api.requests.last.queryParameters['search'], 'creator');
    expect((await api.client.dashboard()).summary['totalReceived'], 5480);
    expect(await api.client.history(days: 7), hasLength(7));
  });
  test('支付域名、金额、原订单号不一致时拒绝', () {
    for (final changed in [
      {...cdkPending(), 'amount': '12.51'},
      {...cdkPending(), 'out_trade_no': 'different'},
      {
        ...cdkPending(),
        'pay_url': 'https://credit.linux.do.evil.test/epay/pay/submit.php?out_trade_no=a&money=12.50',
      },
      {
        ...cdkPending(),
        'pay_url': '${cdkPending()['pay_url']}&out_trade_no=other',
      },
    ]) {
      expect(() => CdkPaymentIntent.fromJson(changed), throwsFormatException);
    }
  });
  test('错误项目路径和空验证码在网络请求前拒绝', () async {
    await expectLater(
      api.client.project('../oauth/logout'),
      throwsFormatException,
    );
    await expectLater(
      api.client.receive('project-1', ''),
      throwsA(isA<CdkApiException>()),
    );
    expect(api.requests, isEmpty);
  });
  test('读取失败后不使用旧资格开放领取', () async {
    await flow.load();
    expect(flow.canReceive, isTrue);
    api.status = 500;
    await flow.load();
    expect(flow.canReceive, isFalse);
    expect(flow.error, isA<DioException>());
  });

  test('冷启动有同账号缓存时直接放行客户端，后台 user-info 完成不误判过期也不重建客户端', () async {
    final userInfo = CdkUserInfo(
      id: 1,
      username: 'alice',
      nickname: 'Alice',
      trustLevel: 3,
      avatarUrl: '',
      score: 88,
    );
    SharedPreferences.setMockInitialValues({
      CdkUserInfoNotifier.enabledKey: true,
      'cdk_user_info': jsonEncode(userInfo.toJson()),
      CdkUserInfoNotifier.cachedUsernameKey: 'alice',
    });
    final prefs = await SharedPreferences.getInstance();
    final pending = Completer<CdkUserInfo?>();
    final requested = Completer<void>();
    late _FakeCdkOAuthService oauth;
    oauth = _FakeCdkOAuthService((expected) {
      expect(expected, 'alice');
      requested.complete();
      return pending.future;
    });
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_LoggedInUser.new),
        cdkOAuthServiceProvider.overrideWithValue(oauth),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(cdkClientProvider, (_, _) {});
    addTearDown(sub.close);

    // user-info 仍在途时，不应误抛 OAuthExpiredException，立即可拿到客户端。
    final client = await container.read(cdkClientProvider.future);
    expect(client.active.value, isTrue);
    await requested.future;
    expect(oauth.calls, 1);

    // 后台 user-info 正常返回同账号后，不应销毁重建已有客户端，且 verifyAccount 零额外请求。
    pending.complete(userInfo);
    await container.read(cdkUserInfoProvider.future);
    await Future<void>.delayed(Duration.zero);
    expect(client.active.value, isTrue);
    expect(await container.read(cdkClientProvider.future), same(client));
    await client.verifyAccount();
    expect(oauth.calls, 1);
  });

  test('无缓存首次加载区分网络错误与授权过期，后台确认 401 时立即撤下客户端', () async {
    SharedPreferences.setMockInitialValues({
      CdkUserInfoNotifier.enabledKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    Future<CdkUserInfo?> Function(String?) handler = (_) async =>
        throw DioException.connectionError(
          requestOptions: RequestOptions(path: '/api/v1/oauth/user-info'),
          reason: 'DNS failed',
        );
    final oauth = _FakeCdkOAuthService((expected) => handler(expected));
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_LoggedInUser.new),
        cdkOAuthServiceProvider.overrideWithValue(oauth),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(cdkClientProvider, (_, _) {});
    addTearDown(sub.close);

    // 网络故障原样抛出 DioException，不误报 OAuthExpiredException。
    await expectLater(
      container.read(cdkClientProvider.future),
      throwsA(isA<DioException>()),
    );

    // 网络恢复后像 CdkSessionGate.retry 一样刷新并重建，可成功恢复。
    handler = (_) async => CdkUserInfo(
      id: 1,
      username: 'alice',
      nickname: 'Alice',
      trustLevel: 3,
      avatarUrl: '',
      score: 88,
    );
    await container.read(cdkUserInfoProvider.notifier).refresh();
    container.invalidate(cdkClientProvider);
    final client = await container.read(cdkClientProvider.future);
    expect(client.active.value, isTrue);

    // 后续确认 401 过期时，立即销毁旧客户端并暴露 OAuthExpiredException。
    handler = (_) async =>
        throw const OAuthExpiredException(serviceName: 'CDK', statusCode: 401);
    await container.read(cdkUserInfoProvider.notifier).refresh();
    await Future<void>.delayed(Duration.zero);
    expect(client.active.value, isFalse);
    await expectLater(
      container.read(cdkClientProvider.future),
      throwsA(isA<OAuthExpiredException>()),
    );
  });

  test('冷启动 user-info 网络失败回退缓存后，领取校验拒绝盲信历史缓存并拦截串号', () async {
    final cachedInfo = CdkUserInfo(
      id: 1,
      username: 'alice',
      nickname: 'Alice',
      trustLevel: 3,
      avatarUrl: '',
      score: 88,
    );
    SharedPreferences.setMockInitialValues({
      CdkUserInfoNotifier.enabledKey: true,
      'cdk_user_info': jsonEncode(cachedInfo.toJson()),
      CdkUserInfoNotifier.cachedUsernameKey: 'alice',
    });
    final prefs = await SharedPreferences.getInstance();
    Future<CdkUserInfo?> Function(String?) handler = (_) async =>
        throw DioException.connectionError(
          requestOptions: RequestOptions(path: '/api/v1/oauth/user-info'),
          reason: 'offline',
        );
    final oauth = _FakeCdkOAuthService((expected) => handler(expected));
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_LoggedInUser.new),
        cdkOAuthServiceProvider.overrideWithValue(oauth),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(cdkClientProvider, (_, _) {});
    addTearDown(sub.close);

    // 详情页可先用本地缓存打开，即使启动查询断网回退缓存也不阻塞展示。
    final client = await container.read(cdkClientProvider.future);
    final fallback = await container.read(cdkUserInfoProvider.future);
    expect(fallback?.username, 'alice');
    expect(oauth.calls, 1);

    // 提交领取前的身份核验不能信任未核实的历史缓存：断网时必须报错保留重试。
    await expectLater(client.verifyAccount(), throwsA(isA<DioException>()));
    expect(oauth.calls, 2);
    expect(client.active.value, isTrue);

    // 网络恢复后重新核验通过，同一会话后续再次核验零额外请求。
    handler = (_) async => cachedInfo;
    await client.verifyAccount();
    expect(oauth.calls, 3);
    await client.verifyAccount();
    expect(oauth.calls, 3);

    // 若新实例仅靠缓存启动，而实时核验发现业务会话属于另一账号，立即撤下客户端并清缓存。
    var mismatchCalls = 0;
    final mismatchContainer = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_LoggedInUser.new),
        cdkOAuthServiceProvider.overrideWithValue(
          _FakeCdkOAuthService((expected) async {
            if (mismatchCalls++ == 0) {
              throw DioException.connectionError(
                requestOptions: RequestOptions(path: '/api/v1/oauth/user-info'),
                reason: 'offline',
              );
            }
            throw const OAuthExpiredException(serviceName: 'CDK');
          }),
        ),
      ],
    );
    addTearDown(mismatchContainer.dispose);
    final mismatchSub = mismatchContainer.listen(cdkClientProvider, (_, _) {});
    addTearDown(mismatchSub.close);

    final mismatchClient = await mismatchContainer.read(cdkClientProvider.future);
    await mismatchContainer.read(cdkUserInfoProvider.future);
    await expectLater(
      mismatchClient.verifyAccount(),
      throwsA(isA<OAuthExpiredException>()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(mismatchClient.active.value, isFalse);
    expect(prefs.getString(CdkUserInfoNotifier.cachedUsernameKey), isNull);
  });

  test('同一账号刷新资料不销毁在途客户端，停用 CDK 服务时立即撤下客户端', () async {
    final userInfo = CdkUserInfo(
      id: 1,
      username: 'alice',
      nickname: 'Alice',
      trustLevel: 3,
      avatarUrl: '',
      score: 88,
    );
    SharedPreferences.setMockInitialValues({
      CdkUserInfoNotifier.enabledKey: true,
      'cdk_user_info': jsonEncode(userInfo.toJson()),
      CdkUserInfoNotifier.cachedUsernameKey: 'alice',
    });
    final prefs = await SharedPreferences.getInstance();
    final oauth = _FakeCdkOAuthService((_) async => userInfo);
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_LoggedInUser.new),
        cdkOAuthServiceProvider.overrideWithValue(oauth),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(cdkClientProvider, (_, _) {});
    addTearDown(sub.close);

    final client = await container.read(cdkClientProvider.future);
    await container.read(cdkUserInfoProvider.future);
    expect(client.active.value, isTrue);

    // 同一账号更新头像、信任等级或未读数时，保持原客户端活跃不断流。
    final userNotifier = container.read(currentUserProvider.notifier) as _LoggedInUser;
    userNotifier.emitProfileRefresh(
      User(
        id: 1,
        username: 'alice',
        trustLevel: 4,
        avatarTemplate: '/avatar/new.png',
        unreadNotifications: 5,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(client.active.value, isTrue);
    expect(await container.read(cdkClientProvider.future), same(client));

    // 带着原账号资料做异步刷新（isLoading 从 false 变 true 再恢复）时同样不销毁原客户端。
    userNotifier.beginAsyncProfileRefresh();
    await Future<void>.delayed(Duration.zero);
    expect(client.active.value, isTrue);
    expect(await container.read(cdkClientProvider.future), same(client));
    userNotifier.emitProfileRefresh(
      User(id: 1, username: 'alice', trustLevel: 4),
    );
    await Future<void>.delayed(Duration.zero);
    expect(client.active.value, isTrue);
    expect(await container.read(cdkClientProvider.future), same(client));

    // 通过服务正常入口停用 CDK 后，旧客户端立即失活并拒绝后续访问。
    await const CdkMetaverseService().disable(container);
    await Future<void>.delayed(Duration.zero);
    expect(client.active.value, isFalse);
    await expectLater(
      container.read(cdkClientProvider.future),
      throwsA(isA<OAuthExpiredException>()),
    );
  });

  test('已核验会话发起普通刷新且仍在途时，领取校验等待该查询并在返回 401 时终止', () async {
    final userInfo = CdkUserInfo(
      id: 1,
      username: 'alice',
      nickname: 'Alice',
      trustLevel: 3,
      avatarUrl: '',
      score: 88,
    );
    SharedPreferences.setMockInitialValues({
      CdkUserInfoNotifier.enabledKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    Completer<CdkUserInfo?>? refreshGate;
    final refreshEntered = Completer<void>();
    final oauth = _FakeCdkOAuthService((_) {
      if (refreshGate != null) {
        refreshEntered.complete();
        return refreshGate.future;
      }
      return Future.value(userInfo);
    });
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_LoggedInUser.new),
        cdkOAuthServiceProvider.overrideWithValue(oauth),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(cdkClientProvider, (_, _) {});
    addTearDown(sub.close);

    // 1. 完成首次在线核验
    final client = await container.read(cdkClientProvider.future);
    await client.verifyAccount();
    expect(oauth.calls, 1);

    // 2. 启动普通余额刷新并保持在途
    refreshGate = Completer<CdkUserInfo?>();
    final refreshing = container.read(cdkUserInfoProvider.notifier).refresh();
    await refreshEntered.future;
    expect(oauth.calls, 2);

    // 3. 在途刷新尚未返回时调用 verifyAccount，不得提前放行
    var verifyFinished = false;
    final verifying = client.verifyAccount().whenComplete(() {
      verifyFinished = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(verifyFinished, isFalse);

    // 4. 在途刷新返回 401，领取核验随之以 OAuthExpiredException 终止，账号转为过期
    final rejected = expectLater(
      verifying,
      throwsA(isA<OAuthExpiredException>()),
    );
    refreshGate.completeError(
      const OAuthExpiredException(serviceName: 'CDK', statusCode: 401),
    );
    await rejected;
    await refreshing;
    await Future<void>.delayed(Duration.zero);
    expect(container.read(cdkUserInfoProvider).error, isA<OAuthExpiredException>());
    expect(client.active.value, isFalse);
  });

  test('提交前账号核验断网失败不置 uncertain，恢复网络刷新后仍可正常领取', () async {
    var verified = false;
    final localApi = CdkFixture();
    final guardedClient = CdkClient(
      dio: Dio()..httpClientAdapter = localApi,
      checkSession: () async {},
      verifyAccount: () async {
        if (!verified) {
          throw DioException.connectionError(
            requestOptions: RequestOptions(path: '/api/v1/oauth/user-info'),
            reason: 'offline before submit',
          );
        }
      },
    );
    final guardedFlow = CdkRedemption(guardedClient, 'project-1');
    addTearDown(() {
      guardedFlow.dispose();
      guardedClient.dispose();
    });

    await guardedFlow.load();
    expect(guardedFlow.canReceive, isTrue);

    // 提交前在线核验断网失败，POST /receive 发送数为 0，不应标为结果不确定。
    await guardedFlow.receive('fixture-token');
    expect(localApi.requests.where((r) => r.method == 'POST'), isEmpty);
    expect(guardedFlow.error, isA<DioException>());
    expect(guardedFlow.uncertain, isFalse);

    // 网络恢复并重新加载确认项目可领、未领取、无待付单后，领取按钮正常可用。
    verified = true;
    await guardedFlow.load();
    expect(guardedFlow.canReceive, isTrue);
    await guardedFlow.receive('fixture-token');
    expect(guardedFlow.delivered, isTrue);
    expect(localApi.requests.where((r) => r.method == 'POST'), hasLength(1));
  });

  test('重新授权先完成确认账号后，晚到的旧在途查询 401 只拒绝旧领取且保留新授权状态', () async {
    final userInfo = CdkUserInfo(
      id: 1,
      username: 'alice',
      nickname: 'Alice',
      trustLevel: 3,
      avatarUrl: '',
      score: 95,
    );
    SharedPreferences.setMockInitialValues({
      CdkUserInfoNotifier.enabledKey: true,
      'cdk_user_info': jsonEncode(userInfo.toJson()),
      CdkUserInfoNotifier.cachedUsernameKey: 'alice',
    });
    final prefs = await SharedPreferences.getInstance();
    var callIndex = 0;
    final oldQueryEntered = Completer<void>();
    final oldQueryGate = Completer<CdkUserInfo?>();
    final oauth = _FakeCdkOAuthService((_) {
      final current = callIndex++;
      if (current == 0) {
        // 初次 build 正常完成
        return Future.value(userInfo);
      }
      if (current == 1) {
        // 重新授权期间发起的旧普通刷新：挂起等待，稍后晚于新授权返回 401
        oldQueryEntered.complete();
        return oldQueryGate.future;
      }
      // 新授权完成后的 confirmFreshSession 查询：立即返回 200
      return Future.value(userInfo);
    });
    final container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_LoggedInUser.new),
        cdkOAuthServiceProvider.overrideWithValue(oauth),
      ],
    );
    addTearDown(container.dispose);

    final sub = container.listen(cdkClientProvider, (_, _) {});
    addTearDown(sub.close);

    final client = await container.read(cdkClientProvider.future);
    await container.read(cdkUserInfoProvider.future);
    final notifier = container.read(cdkUserInfoProvider.notifier);

    // 1. 普通余额刷新发起旧查询，旧领取前核验开始等待该查询
    final staleRefresh = notifier.refresh();
    await oldQueryEntered.future;
    final staleVerify = client.verifyAccount();
    final staleVerifyRejected = expectLater(
      staleVerify,
      throwsA(isA<OAuthExpiredException>()),
    );
    await Future<void>.delayed(Duration.zero);

    // 2. 新的授权先完成并在线确认当前账号
    expect(await notifier.confirmFreshSession(), isTrue);
    expect(notifier.isLiveVerifiedFor('alice'), isTrue);

    // 3. 旧查询随后返回 401：旧领取被拒绝，但新授权的缓存、核验标记与客户端均保持有效
    oldQueryGate.completeError(
      const OAuthExpiredException(serviceName: 'CDK', statusCode: 401),
    );
    await staleVerifyRejected;
    await staleRefresh;
    await Future<void>.delayed(Duration.zero);

    expect(prefs.getString(CdkUserInfoNotifier.cachedUsernameKey), 'alice');
    expect(prefs.getString('cdk_user_info'), isNotNull);
    expect(notifier.isLiveVerifiedFor('alice'), isTrue);
    expect(container.read(cdkUserInfoProvider).value?.username, 'alice');
    expect(container.read(cdkUserInfoProvider).hasError, isFalse);
    expect(client.active.value, isTrue);

    // 新领取再次核验可直接复用新授权的在线确认结果，零额外请求通过
    final callsBeforeNewVerify = oauth.calls;
    await client.verifyAccount();
    expect(oauth.calls, callsBeforeNewVerify);
  });
}
