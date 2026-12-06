import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/cdk_providers.dart';
import '../../../providers/core_providers.dart';
import '../../../providers/theme_provider.dart';
import '../../../services/network/exceptions/oauth_exception.dart';
import '../services/cdk_client.dart';

final cdkClientProvider = FutureProvider.autoDispose<CdkClient>((ref) async {
  // 只监听账号身份与无用户时的初始加载态；同一账号刷新头像、通知数、信任等级，
  // 或带着原用户资料做异步刷新（copyWithPrevious 置 isLoading=true）时均复用现有客户端。
  final identity = ref.watch(
    currentUserProvider.select(
      (s) => (
        id: s.value?.id,
        username: s.value?.username,
        waitingInitialUser: s.value == null && s.isLoading,
      ),
    ),
  );
  var userId = identity.id;
  var username = identity.username;
  if (username == null && identity.waitingInitialUser) {
    final loaded = await ref.watch(currentUserProvider.future);
    userId = loaded?.id;
    username = loaded?.username;
  }
  final preferences = ref.watch(sharedPreferencesProvider);
  if (username == null ||
      preferences.getBool(CdkUserInfoNotifier.enabledKey) != true) {
    throw const OAuthExpiredException(serviceName: 'CDK');
  }

  final cachedMatches =
      preferences.getString(CdkUserInfoNotifier.cachedUsernameKey) == username;
  final invalid = ref.watch(
    cdkUserInfoProvider.select(
      (v) =>
          v.error is OAuthExpiredException ||
          // 正常启用态只会处于 loading / error / 非空用户信息；
          // 非加载且无错的 null 代表服务已被停用或会话清空，须立即撤下客户端。
          (!v.isLoading && !v.hasError && v.value == null) ||
          (v.value != null && v.value!.username != username),
    ),
  );
  if (invalid) {
    throw const OAuthExpiredException(serviceName: 'CDK');
  }
  if (!cachedMatches &&
      ref.read(cdkUserInfoProvider).value?.username != username) {
    final info = await ref.watch(cdkUserInfoProvider.future);
    if (info?.username != username) {
      throw const OAuthExpiredException(serviceName: 'CDK');
    }
  }

  Future<void> check() async {
    final current = ref.read(currentUserProvider).value;
    if (!ref.mounted ||
        preferences.getBool(CdkUserInfoNotifier.enabledKey) != true ||
        current?.username != username ||
        (userId != null && current?.id != userId)) {
      throw const OAuthExpiredException(serviceName: 'CDK');
    }
    final latest = ref.read(cdkUserInfoProvider);
    if (latest.error is OAuthExpiredException ||
        (!latest.isLoading && !latest.hasError && latest.value == null) ||
        (latest.value != null && latest.value!.username != username)) {
      throw const OAuthExpiredException(serviceName: 'CDK');
    }
  }

  Future<void> verify() async {
    await check();
    await ref.read(cdkUserInfoProvider.notifier).verifyLiveSession(username!);
    await check();
  }

  final client = CdkClient(checkSession: check, verifyAccount: verify);
  ref.onDispose(client.dispose);
  return client;
});
