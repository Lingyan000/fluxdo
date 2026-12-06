import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/cdk_user_info.dart';
import '../services/auth_session.dart';
import '../services/cdk_oauth_service.dart';
import '../services/network/exceptions/oauth_exception.dart';
import 'core_providers.dart';

final cdkOAuthServiceProvider = Provider((ref) => CdkOAuthService());

final cdkUserInfoProvider =
    AsyncNotifierProvider<CdkUserInfoNotifier, CdkUserInfo?>(() {
      return CdkUserInfoNotifier();
    });

class CdkUserInfoNotifier extends AsyncNotifier<CdkUserInfo?> {
  static const String _cacheKey = 'cdk_user_info';
  /// 开关状态的存储键。元宇宙页与卡片都按这个键读写。
  static const String enabledKey = 'cdk_enabled';
  static const String cachedUsernameKey = 'cdk_user_info_username';

  // 防止 build() 与 refresh() 在 notifier 首次创建时并发触发同接口，
  // 复用同一个 in-flight future
  Future<CdkUserInfo?>? _inFlightFetch;
  int _requestGeneration = 0;

  // 记录当前业务会话内已由服务端 user-info 实时核验过的账号；
  // 断网回退的历史缓存仅用于界面展示，不能作为领取提交前的身份凭证。
  String? _verifiedUsername;
  int? _verifiedAuthGeneration;
  int? _verifiedRequestGeneration;

  bool isLiveVerifiedFor(String username) =>
      _verifiedUsername == username &&
      _verifiedAuthGeneration == AuthSession().generation &&
      _verifiedRequestGeneration == _requestGeneration;

  void _clearLiveVerification() {
    _verifiedUsername = null;
    _verifiedAuthGeneration = null;
    _verifiedRequestGeneration = null;
  }

  @override
  Future<CdkUserInfo?> build() async {
    _clearLiveVerification();
    final generation = _requestGeneration;
    final service = ref.read(cdkOAuthServiceProvider);
    ref.onDispose(() {
      _requestGeneration++;
      _inFlightFetch = null;
      _clearLiveVerification();
      service.cancelPendingRequests();
    });
    final prefs = await SharedPreferences.getInstance();
    // 只 watch username:currentUser 对象其他字段刷新时不应触发 CDK 接口的重新请求
    final currentUsername = ref.watch(
      currentUserProvider.select((value) => value.value?.username),
    );
    final username =
        currentUsername ??
        (await ref.watch(currentUserProvider.future))?.username;
    if (username == null) {
      await _clearCache(prefs);
      return null;
    }
    final enabled = prefs.getBool(enabledKey) ?? false;

    if (!enabled) return null;

    // 先读取缓存，用于网络失败时兜底
    CdkUserInfo? cachedInfo;
    final cached = prefs.getString(_cacheKey);
    if (cached != null) {
      try {
        final cachedUser = prefs.getString(cachedUsernameKey);
        if (cachedUser != null && cachedUser != username) {
          await _clearCache(prefs);
        } else {
          cachedInfo = CdkUserInfo.fromJson(
            jsonDecode(cached) as Map<String, dynamic>,
          );
        }
      } catch (_) {
        // 缓存损坏，忽略
      }
    }

    try {
      return await _fetchUserInfo();
    } on OAuthExpiredException catch (_) {
      if (!ref.mounted || generation != _requestGeneration) return null;
      _clearLiveVerification();
      // 授权过期：清除缓存，让错误状态透传到 UI
      await _clearCache(prefs);
      rethrow;
    } catch (e) {
      if (!ref.mounted || generation != _requestGeneration) return null;
      if (OAuthErrorPolicy.isCfChallenge(e)) rethrow;
      if (cachedInfo != null) return cachedInfo;
      rethrow;
    }
  }

  Future<CdkUserInfo?> _fetchUserInfo() {
    if (_inFlightFetch != null) return _inFlightFetch!;
    // 发起新一轮在线查询时立即作废旧核验标记，确保在途刷新未返回前
    // 领取核验必须等待本次最新结果，若返回 401 则同步拦截领取。
    _clearLiveVerification();
    late final Future<CdkUserInfo?> future;
    future = _doFetchUserInfo().whenComplete(() {
      if (identical(_inFlightFetch, future)) _inFlightFetch = null;
    });
    return _inFlightFetch = future;
  }

  Future<CdkUserInfo?> _doFetchUserInfo() async {
    final generation = _requestGeneration;
    final authGeneration = AuthSession().generation;
    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool(enabledKey) ?? false;

    if (!enabled) return null;

    final currentUser = await ref.read(currentUserProvider.future);
    if (currentUser == null ||
        !ref.mounted ||
        generation != _requestGeneration ||
        !AuthSession().isValid(authGeneration)) {
      return null;
    }

    final service = ref.read(cdkOAuthServiceProvider);
    final userInfo = await service.getUserInfo(
      expectedUsername: currentUser.username,
    );
    if (!ref.mounted ||
        generation != _requestGeneration ||
        !AuthSession().isValid(authGeneration) ||
        !(prefs.getBool(enabledKey) ?? false)) {
      return null;
    }

    if (userInfo != null) {
      _verifiedUsername = userInfo.username;
      _verifiedAuthGeneration = authGeneration;
      _verifiedRequestGeneration = generation;
      await prefs.setString(_cacheKey, jsonEncode(userInfo.toJson()));
      await prefs.setString(cachedUsernameKey, userInfo.username);
    }

    return userInfo;
  }

  Future<void> _recordExpired(
    OAuthExpiredException error,
    StackTrace st, {
    required int expectedGeneration,
  }) async {
    if (!ref.mounted || expectedGeneration != _requestGeneration) return;
    _clearLiveVerification();
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted || expectedGeneration != _requestGeneration) return;
    await _clearCache(prefs);
    if (ref.mounted && expectedGeneration == _requestGeneration) {
      state = AsyncValue.error(error, st);
    }
  }

  /// 提交领取前确保当前业务会话已由服务端实时确认归属 [expectedUsername]。
  ///
  /// 优先等待任何在途查询完成；若在途查询返回 401 或失败则直接阻断领取。
  /// 若等待期间发生了新的授权或会话切换（代次推进），旧查询的结果只阻断本次旧领取，
  /// 不回写清空新授权已确认的缓存、核验标记或状态。
  Future<void> verifyLiveSession(String expectedUsername) async {
    final entryGeneration = _requestGeneration;
    final entryAuthGeneration = AuthSession().generation;
    final inFlight = _inFlightFetch;
    if (inFlight != null) {
      try {
        await inFlight;
      } on OAuthExpiredException catch (e, st) {
        await _recordExpired(e, st, expectedGeneration: entryGeneration);
        rethrow;
      }
      if (!ref.mounted ||
          entryGeneration != _requestGeneration ||
          !AuthSession().isValid(entryAuthGeneration)) {
        throw const OAuthExpiredException(serviceName: 'CDK');
      }
    }
    if (isLiveVerifiedFor(expectedUsername)) return;

    final generation = _requestGeneration;
    final authGeneration = AuthSession().generation;
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted ||
        generation != _requestGeneration ||
        !AuthSession().isValid(authGeneration) ||
        !(prefs.getBool(enabledKey) ?? false)) {
      throw const OAuthExpiredException(serviceName: 'CDK');
    }
    try {
      final info = await _fetchUserInfo();
      if (!ref.mounted ||
          generation != _requestGeneration ||
          !AuthSession().isValid(authGeneration) ||
          !(prefs.getBool(enabledKey) ?? false) ||
          info?.username != expectedUsername ||
          !isLiveVerifiedFor(expectedUsername)) {
        throw const OAuthExpiredException(serviceName: 'CDK');
      }
      state = AsyncValue.data(info);
    } on OAuthExpiredException catch (e, st) {
      await _recordExpired(e, st, expectedGeneration: generation);
      rethrow;
    }
  }

  /// 开启或重新授权完成后，发起一次全新的在线账号核验。
  ///
  /// - 成功确认当前论坛账号的业务信息时返回 `true`；
  /// - 确认途中服务被停用、清空或主站会话切换（代次变更）时返回 `false`；
  /// - 主站未登录、业务会话仍过期（401）、遇到 CF 安全验证或网络故障时抛出对应异常。
  Future<bool> confirmFreshSession() async {
    _requestGeneration++;
    _inFlightFetch = null;
    _clearLiveVerification();
    final generation = _requestGeneration;
    final authGeneration = AuthSession().generation;
    final previousData = state.value;
    // ignore: invalid_use_of_internal_member
    state = const AsyncLoading<CdkUserInfo?>().copyWithPrevious(state);

    bool isCancelled() =>
        !ref.mounted ||
        generation != _requestGeneration ||
        !AuthSession().isValid(authGeneration);

    try {
      final prefs = await SharedPreferences.getInstance();
      if (isCancelled() || !(prefs.getBool(enabledKey) ?? false)) {
        return false;
      }
      final currentUser = await ref.read(currentUserProvider.future);
      if (isCancelled() || !(prefs.getBool(enabledKey) ?? false)) {
        return false;
      }
      if (currentUser == null) {
        await _clearCache(prefs);
        if (!isCancelled()) state = const AsyncValue.data(null);
        throw const OAuthExpiredException(serviceName: 'CDK');
      }

      final result = await _fetchUserInfo();
      if (isCancelled() || !(prefs.getBool(enabledKey) ?? false)) {
        return false;
      }
      if (result == null || result.username != currentUser.username) {
        await _clearCache(prefs);
        if (!isCancelled()) {
          state = AsyncValue.error(
            const OAuthExpiredException(serviceName: 'CDK'),
            StackTrace.current,
          );
        }
        throw const OAuthExpiredException(serviceName: 'CDK');
      }
      state = AsyncValue.data(result);
      return true;
    } catch (e, st) {
      if (isCancelled()) return false;
      final prefs = await SharedPreferences.getInstance();
      if (isCancelled() || !(prefs.getBool(enabledKey) ?? false)) {
        return false;
      }
      if (e is OAuthExpiredException) {
        _clearLiveVerification();
        await _clearCache(prefs);
        if (isCancelled()) return false;
        state = AsyncValue.error(e, st);
      } else if (OAuthErrorPolicy.isCfChallenge(e)) {
        // ignore: invalid_use_of_internal_member
        state = AsyncValue<CdkUserInfo?>.error(e, st).copyWithPrevious(state);
      } else if (previousData != null) {
        state = AsyncValue.data(previousData);
      } else {
        state = AsyncValue.error(e, st);
      }
      rethrow;
    }
  }

  Future<void> refresh() async {
    final generation = _requestGeneration;
    final previousData = state.value;
    // ignore: invalid_use_of_internal_member
    state = const AsyncLoading<CdkUserInfo?>().copyWithPrevious(state);
    try {
      final result = await _fetchUserInfo();
      if (!ref.mounted || generation != _requestGeneration) return;
      state = AsyncValue.data(result);
    } catch (e, st) {
      if (!ref.mounted || generation != _requestGeneration) return;
      if (e is OAuthExpiredException) {
        _clearLiveVerification();
        // 登录态过期：清除缓存并立即反映到 UI
        final prefs = await SharedPreferences.getInstance();
        if (!ref.mounted || generation != _requestGeneration) return;
        await _clearCache(prefs);
        if (!ref.mounted || generation != _requestGeneration) return;
        state = AsyncValue.error(e, st);
      } else if (OAuthErrorPolicy.isCfChallenge(e)) {
        // 需要验证时保留缓存，但不把旧数据伪装成本次请求成功。
        // ignore: invalid_use_of_internal_member
        state = AsyncValue<CdkUserInfo?>.error(e, st).copyWithPrevious(state);
      } else if (previousData != null) {
        // 网络错误等：保留旧数据
        state = AsyncValue.data(previousData);
      } else {
        state = AsyncValue.error(e, st);
      }
    }
  }

  /// 用户已手动通过 CF，取消旧请求并立即重新读取业务会话。
  Future<void> refreshAfterCfVerification() {
    _requestGeneration++;
    _inFlightFetch = null;
    _clearLiveVerification();
    ref.read(cdkOAuthServiceProvider).cancelPendingRequests();
    return refresh();
  }

  Future<void> clear() async {
    _requestGeneration++;
    _inFlightFetch = null;
    _clearLiveVerification();
    ref.read(cdkOAuthServiceProvider).cancelPendingRequests();
    final prefs = await SharedPreferences.getInstance();
    await _clearCache(prefs);
    state = const AsyncValue.data(null);
  }

  Future<void> disable() async {
    _requestGeneration++;
    _inFlightFetch = null;
    _clearLiveVerification();
    ref.read(cdkOAuthServiceProvider).cancelPendingRequests();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(enabledKey, false);
    await _clearCache(prefs);
    state = const AsyncValue.data(null);
  }

  Future<void> _clearCache(SharedPreferences prefs) async {
    await prefs.remove(_cacheKey);
    await prefs.remove(cachedUsernameKey);
  }
}
