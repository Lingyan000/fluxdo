import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/cdk_providers.dart';
import '../../../providers/core_providers.dart';
import '../../../providers/theme_provider.dart';
import '../../../services/network/exceptions/oauth_exception.dart';
import '../services/cdk_client.dart';

final cdkClientProvider = FutureProvider.autoDispose<CdkClient>((ref) async {
  final userState = ref.watch(currentUserProvider);
  final username =
      userState.value?.username ??
      (userState.isLoading
          ? (await ref.watch(currentUserProvider.future))?.username
          : null);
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
    if (!ref.mounted ||
        preferences.getBool(CdkUserInfoNotifier.enabledKey) != true ||
        ref.read(currentUserProvider).value?.username != username) {
      throw const OAuthExpiredException(serviceName: 'CDK');
    }
    final latest = ref.read(cdkUserInfoProvider);
    if (latest.error is OAuthExpiredException ||
        (latest.value != null && latest.value!.username != username)) {
      throw const OAuthExpiredException(serviceName: 'CDK');
    }
  }

  Future<void> verify() async {
    await check();
    final latest = ref.read(cdkUserInfoProvider);
    if (latest.value?.username != username) {
      final info = latest.isLoading
          ? await ref.read(cdkUserInfoProvider.future)
          : await ref
                .read(cdkOAuthServiceProvider)
                .getUserInfo(expectedUsername: username);
      if (info?.username != username) {
        throw const OAuthExpiredException(serviceName: 'CDK');
      }
    }
    await check();
  }

  final client = CdkClient(checkSession: check, verifyAccount: verify);
  ref.onDispose(client.dispose);
  return client;
});
