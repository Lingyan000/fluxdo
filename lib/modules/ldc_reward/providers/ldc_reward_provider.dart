import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../l10n/s.dart';
import '../../../providers/secret_store_provider.dart';
import '../../../providers/theme_provider.dart' show sharedPreferencesProvider;
import '../models/ldc_reward_credentials.dart';
import '../models/reward_request.dart';
import '../models/reward_result.dart';
import '../services/ldc_reward_credential_store.dart';
import '../services/ldc_reward_service.dart';

/// 凭证管理 Provider
final ldcRewardCredentialsProvider =
    AsyncNotifierProvider<LdcRewardCredentialsNotifier, LdcRewardCredentials?>(
      LdcRewardCredentialsNotifier.new,
    );

final ldcRewardCredentialStoreProvider = Provider<LdcRewardCredentialStore>((
  ref,
) {
  return LdcRewardCredentialStore(
    secretStore: ref.watch(secretStoreProvider),
    preferences: ref.watch(sharedPreferencesProvider),
  );
});

class LdcRewardCredentialsNotifier
    extends AsyncNotifier<LdcRewardCredentials?> {
  Future<void> _mutationQueue = Future.value();

  @override
  Future<LdcRewardCredentials?> build() =>
      ref.watch(ldcRewardCredentialStoreProvider).load();

  /// 保存凭证
  Future<void> save(String clientId, String clientSecret) {
    final credentials = LdcRewardCredentials(
      clientId: clientId,
      clientSecret: clientSecret,
    );
    return _enqueueMutation(() async {
      await ref.read(ldcRewardCredentialStoreProvider).save(credentials);
      state = AsyncData(credentials);
    });
  }

  /// 清除凭证
  Future<void> clear() {
    return _enqueueMutation(() async {
      await ref.read(ldcRewardCredentialStoreProvider).clear();
      state = const AsyncData(null);
    });
  }

  Future<void> _enqueueMutation(Future<void> Function() operation) {
    final next = _mutationQueue
        .catchError((Object _) {})
        .then((_) => operation());
    _mutationQueue = next;
    return next;
  }
}

/// 打赏防重复管理
/// 同一 topicId_postId_userId 在 2 分钟内不可重复打赏
class _RewardCooldown {
  static final Map<String, DateTime> _pending = {};
  static const _cooldown = Duration(minutes: 2);
  static const int _maxEntries = 128;
  static DateTime Function() _now = DateTime.now;

  static String _key(int topicId, int postId, int userId) =>
      '${topicId}_${postId}_$userId';

  static void _pruneExpired(DateTime now) {
    _pending.removeWhere(
      (_, expireAt) => expireAt.difference(now).inSeconds <= 0,
    );
  }

  /// 检查是否在冷却期内，返回剩余秒数；不在冷却期返回 null
  static int? check(int topicId, int postId, int userId) {
    final now = _now();
    _pruneExpired(now);
    final key = _key(topicId, postId, userId);
    final expireAt = _pending[key];
    if (expireAt == null) return null;
    final remaining = expireAt.difference(now).inSeconds;
    if (remaining <= 0) {
      _pending.remove(key);
      return null;
    }
    return remaining;
  }

  static void mark(int topicId, int postId, int userId) {
    final now = _now();
    _pruneExpired(now);
    final key = _key(topicId, postId, userId);
    // 重新插入到尾部，确保 LinkedHashMap 头部始终是最早过期的条目
    _pending.remove(key);
    _pending[key] = now.add(_cooldown);
    while (_pending.length > _maxEntries) {
      _pending.remove(_pending.keys.first);
    }
  }

  static int get length => _pending.length;

  static void reset({DateTime Function()? clock}) {
    _pending.clear();
    _now = clock ?? DateTime.now;
  }
}

/// 测试辅助：获取当前打赏冷却表条目数。
@visibleForTesting
int get debugRewardCooldownLength => _RewardCooldown.length;

/// 测试辅助：重置打赏冷却表并可选注入时钟。
@visibleForTesting
void debugResetRewardCooldown({DateTime Function()? clock}) =>
    _RewardCooldown.reset(clock: clock);

/// 测试辅助：直接标记一条打赏冷却记录（用于边界与淘汰测试）。
@visibleForTesting
void debugMarkRewardCooldown({
  required int topicId,
  required int postId,
  required int userId,
}) => _RewardCooldown.mark(topicId, postId, userId);

/// 检查打赏冷却期，返回剩余秒数；不在冷却期返回 null
int? checkRewardCooldown({
  required int topicId,
  required int postId,
  required int userId,
}) => _RewardCooldown.check(topicId, postId, userId);

/// 执行打赏
Future<LdcRewardResult> executeReward({
  required LdcRewardCredentials credentials,
  required int userId,
  required String username,
  required double amount,
  required int topicId,
  required int postId,
  String? remark,
  @visibleForTesting LdcRewardService Function(
    LdcRewardCredentials credentials,
  )? serviceFactory,
}) async {
  // 防重复检查
  final remaining = _RewardCooldown.check(topicId, postId, userId);
  if (remaining != null) {
    return LdcRewardResult.error(S.current.reward_duplicateWarning(remaining));
  }

  final service =
      serviceFactory?.call(credentials) ??
      LdcRewardService(
        clientId: credentials.clientId,
        clientSecret: credentials.clientSecret,
      );

  final request = LdcRewardRequest(
    userId: userId,
    username: username,
    amount: amount,
    outTradeNo: LdcRewardRequest.generateTradeNo(topicId, postId),
    remark: remark,
  );

  final LdcRewardResult result;
  try {
    result = await service.distribute(request);
  } finally {
    service.close();
  }

  // 成功后标记冷却
  if (result.success) {
    _RewardCooldown.mark(topicId, postId, userId);
  }

  return result;
}
