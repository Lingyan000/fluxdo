import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/modules/ldc_reward/models/ldc_reward_credentials.dart';
import 'package:fluxdo/modules/ldc_reward/models/reward_request.dart';
import 'package:fluxdo/modules/ldc_reward/models/reward_result.dart';
import 'package:fluxdo/modules/ldc_reward/providers/ldc_reward_provider.dart';
import 'package:fluxdo/modules/ldc_reward/services/ldc_reward_service.dart';
import 'package:fluxdo/providers/secret_store_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/storage/secret_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<ProviderContainer> createContainer() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    return ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        secretStoreProvider.overrideWithValue(InMemorySecretStore()),
      ],
    );
  }

  test('用户连续修改凭证后 Provider 保持最后一次值', () async {
    final container = await createContainer();
    addTearDown(container.dispose);
    await container.read(ldcRewardCredentialsProvider.future);
    final notifier = container.read(ldcRewardCredentialsProvider.notifier);

    await notifier.save('id-1', 'secret-1');
    await notifier.save('id-2', 'secret-2');

    final current = container.read(ldcRewardCredentialsProvider).requireValue;
    expect(current?.clientId, 'id-2');
    expect(current?.clientSecret, 'secret-2');
  });

  test('清除凭证后状态与持久化内容同时清空', () async {
    final container = await createContainer();
    addTearDown(container.dispose);
    await container.read(ldcRewardCredentialsProvider.future);
    final notifier = container.read(ldcRewardCredentialsProvider.notifier);

    await notifier.save('id', 'secret');
    await notifier.clear();

    expect(container.read(ldcRewardCredentialsProvider).requireValue, isNull);

    container.invalidate(ldcRewardCredentialsProvider);
    expect(await container.read(ldcRewardCredentialsProvider.future), isNull);
  });

  group('LdcRewardService 与 executeReward Dio 资源释放', () {
    const credentials = LdcRewardCredentials(
      clientId: 'client-1234',
      clientSecret: 'secret-5678',
    );

    test('LdcRewardService.close() 幂等关闭内部 Dio 适配器', () {
      final adapter = _RewardTestAdapter(
        (_) async => ResponseBody.fromString('{}', 200),
      );
      final service = LdcRewardService(
        clientId: credentials.clientId,
        clientSecret: credentials.clientSecret,
        dioFactory: () => Dio()..httpClientAdapter = adapter,
      );

      service.close();
      service.dispose();

      expect(adapter.closeCalls, 1);
      expect(adapter.lastCloseForce, isFalse);
    });

    test('executeReward 成功与服务端失败时都会在 finally 中关闭 service', () async {
      final okAdapter = _RewardTestAdapter(
        (_) async => ResponseBody.fromString(
          jsonEncode({
            'data': {'trade_no': 'T-OK-1'},
          }),
          200,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        ),
      );
      final okResult = await executeReward(
        credentials: credentials,
        userId: 1001,
        username: 'alice',
        amount: 5,
        topicId: 9001,
        postId: 1,
        serviceFactory: (c) => LdcRewardService(
          clientId: c.clientId,
          clientSecret: c.clientSecret,
          dioFactory: () => Dio()..httpClientAdapter = okAdapter,
        ),
      );
      expect(okResult.success, isTrue);
      expect(okAdapter.closeCalls, 1);

      final failAdapter = _RewardTestAdapter(
        (options) async => throw DioException.badResponse(
          statusCode: 400,
          requestOptions: options,
          response: Response<dynamic>(
            requestOptions: options,
            statusCode: 400,
            data: {'msg': '余额不足'},
          ),
        ),
      );
      final failResult = await executeReward(
        credentials: credentials,
        userId: 1002,
        username: 'bob',
        amount: 10,
        topicId: 9002,
        postId: 2,
        serviceFactory: (c) => LdcRewardService(
          clientId: c.clientId,
          clientSecret: c.clientSecret,
          dioFactory: () => Dio()..httpClientAdapter = failAdapter,
        ),
      );
      expect(failResult.success, isFalse);
      expect(failResult.errorMsg, contains('余额不足'));
      expect(failAdapter.closeCalls, 1);
    });

    test('executeReward 在 distribute 抛出未捕获异常时仍关闭 service', () async {
      final throwingService = _ThrowingRewardService();

      await expectLater(
        executeReward(
          credentials: credentials,
          userId: 1003,
          username: 'carol',
          amount: 1,
          topicId: 9003,
          postId: 3,
          serviceFactory: (_) => throwingService,
        ),
        throwsStateError,
      );

      expect(throwingService.closed, isTrue);
    });
  });
}

class _RewardTestAdapter implements HttpClientAdapter {
  _RewardTestAdapter(this._handler);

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

class _ThrowingRewardService extends LdcRewardService {
  _ThrowingRewardService()
    : super(
        clientId: 'client-throw',
        clientSecret: 'secret-throw',
        dioFactory: () => Dio()
          ..httpClientAdapter = _RewardTestAdapter(
            (_) async => ResponseBody.fromString('{}', 200),
          ),
      );

  bool closed = false;

  @override
  Future<LdcRewardResult> distribute(LdcRewardRequest request) {
    throw StateError('boom');
  }

  @override
  void close({bool force = false}) {
    closed = true;
    super.close(force: force);
  }
}
