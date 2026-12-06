import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/s.dart';
import '../../ldc_reward/ldc_reward.dart';
import '../../../providers/cdk_providers.dart';
import '../../../providers/ldc_providers.dart';
import '../../../providers/theme_provider.dart';
import '../../../widgets/cdk_balance_card.dart';
import '../../../widgets/ldc_balance_card.dart';
import '../core/metaverse_service.dart';
import '../core/metaverse_link_rule.dart';
import '../metaverse_registry.dart';
import '../../cdk/ui/cdk_project_page.dart';

/// LDC 与 CDK 的共同实现：linux.do Connect 授权 + 余额卡片。
///
/// 两者的差异只有服务标识、存储键、授权服务与卡片，其余流程完全一致，
/// 所以在这里实现一次，由子类填空。
abstract class _LinuxDoBalanceService extends MetaverseService {
  const _LinuxDoBalanceService();

  /// 开关状态的存储键（`ldc_enabled` / `cdk_enabled`）。
  String get enabledKey;

  /// 等待用户信息的首个结果，用于刷新前对齐，避免并发导致状态错乱。
  Future<void> awaitUserInfo(ProviderContainer container);

  Future<void> refreshUserInfo(ProviderContainer container);

  /// 开启或重新授权后立即发起一次新查询；返回 `false` 表示途中被停用或切换会话取消，失败直接抛异常。
  Future<bool> confirmUserInfo(ProviderContainer container);

  Future<void> disableUserInfo(ProviderContainer container);

  Future<bool> authorize(BuildContext context, ProviderContainer container);

  Future<void> oauthLogout(ProviderContainer container);

  Widget buildBalanceCard({
    required bool isProcessing,
    required VoidCallback onDisable,
    required VoidCallback onReauthorize,
  });

  @override
  bool isEnabled(ProviderContainer container) =>
      container.read(sharedPreferencesProvider).getBool(enabledKey) ?? false;

  @override
  Future<bool> enable(BuildContext context, ProviderContainer container) async {
    final wasEnabled = isEnabled(container);
    if (!await authorize(context, container)) return false;
    await setMetaverseServiceEnabled(container, enabledKey, true);
    try {
      final confirmed = await confirmUserInfo(container);
      if (!confirmed) {
        if (!wasEnabled && isEnabled(container)) {
          await disableUserInfo(container);
          await setMetaverseServiceEnabled(container, enabledKey, false);
        }
        return false;
      }
      return true;
    } catch (_) {
      if (!wasEnabled) {
        await disableUserInfo(container);
        await setMetaverseServiceEnabled(container, enabledKey, false);
      }
      rethrow;
    }
  }

  @override
  Future<void> disable(ProviderContainer container) async {
    try {
      await oauthLogout(container);
    } catch (_) {
      // 忽略登出错误：本地开关和缓存必须清干净，否则界面会一直显示旧状态。
    }
    await disableUserInfo(container);
    await setMetaverseServiceEnabled(container, enabledKey, false);
  }

  @override
  Future<bool> reauthorize(
    BuildContext context,
    ProviderContainer container,
  ) async {
    if (!await authorize(context, container)) return false;
    return confirmUserInfo(container);
  }

  @override
  Future<void> refresh(
    ProviderContainer container, {
    required bool Function() isActive,
  }) async {
    if (!isEnabled(container)) return;
    await awaitUserInfo(container);
    if (!isActive()) return;
    // 不等待：刷新在后台进行，界面不必等网络。
    unawaited(refreshUserInfo(container));
  }

  @override
  Widget buildCard(BuildContext context, MetaverseCardHost host) =>
      buildBalanceCard(
        isProcessing: host.isProcessing,
        onDisable: host.onDisable,
        onReauthorize: host.onReauthorize,
      );
}

/// LDC 积分服务。
class LdcMetaverseService extends _LinuxDoBalanceService {
  const LdcMetaverseService();

  @override
  String get id => 'ldc';

  @override
  String get enabledKey => LdcUserInfoNotifier.enabledKey;

  @override
  IconData get icon => Symbols.storefront_rounded;

  @override
  String title(BuildContext context) => context.l10n.metaverse_ldcService;

  @override
  String description(BuildContext context) => context.l10n.metaverse_ldcDesc;

  @override
  String enabledMessage() => S.current.metaverse_ldcAuthSuccess;

  @override
  String reauthorizedMessage() => S.current.metaverse_ldcReauthSuccess;

  @override
  Future<void> awaitUserInfo(ProviderContainer container) async {
    await container.read(ldcUserInfoProvider.future).catchError((_) => null);
  }

  @override
  Future<void> refreshUserInfo(ProviderContainer container) =>
      container.read(ldcUserInfoProvider.notifier).refresh();

  @override
  Future<bool> confirmUserInfo(ProviderContainer container) =>
      container.read(ldcUserInfoProvider.notifier).confirmFreshSession();

  @override
  Future<void> disableUserInfo(ProviderContainer container) =>
      container.read(ldcUserInfoProvider.notifier).disable();

  @override
  Future<bool> authorize(BuildContext context, ProviderContainer container) =>
      container.read(ldcOAuthServiceProvider).authorize(context);

  @override
  Future<void> oauthLogout(ProviderContainer container) =>
      container.read(ldcOAuthServiceProvider).logout();

  @override
  Widget buildBalanceCard({
    required bool isProcessing,
    required VoidCallback onDisable,
    required VoidCallback onReauthorize,
  }) => LdcBalanceCard(
    isProcessing: isProcessing,
    onDisable: onDisable,
    onReauthorize: onReauthorize,
    footer: const LdcRewardConfigTile(embedded: true),
  );
}

/// CDK 服务。
class CdkMetaverseService extends _LinuxDoBalanceService {
  const CdkMetaverseService();

  @override
  String get id => 'cdk';

  @override
  List<MetaverseLinkRule> get linkRules => [
    MetaverseLinkRule.parse(
      host: 'cdk.linux.do',
      path: '/receive/:id',
      page: 'receive',
    )!,
  ];

  @override
  Future<void> openPage(
    BuildContext context,
    String page,
    Map<String, Object?> params,
  ) async {
    final id = params['id'];
    if (page == 'receive' &&
        id is String &&
        RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id)) {
      await CdkProjectPage.open(context, id);
    }
  }

  @override
  String get enabledKey => CdkUserInfoNotifier.enabledKey;

  @override
  IconData get icon => Symbols.token_rounded;

  @override
  bool get useTertiaryTone => true;

  @override
  String title(BuildContext context) => context.l10n.metaverse_cdkService;

  @override
  String description(BuildContext context) => context.l10n.metaverse_cdkDesc;

  @override
  String enabledMessage() => S.current.metaverse_cdkAuthSuccess;

  @override
  String reauthorizedMessage() => S.current.metaverse_cdkReauthSuccess;

  @override
  Future<void> awaitUserInfo(ProviderContainer container) async {
    await container.read(cdkUserInfoProvider.future).catchError((_) => null);
  }

  @override
  Future<void> refreshUserInfo(ProviderContainer container) =>
      container.read(cdkUserInfoProvider.notifier).refresh();

  @override
  Future<bool> confirmUserInfo(ProviderContainer container) =>
      container.read(cdkUserInfoProvider.notifier).confirmFreshSession();

  @override
  Future<void> disableUserInfo(ProviderContainer container) =>
      container.read(cdkUserInfoProvider.notifier).disable();

  @override
  Future<bool> authorize(BuildContext context, ProviderContainer container) =>
      container.read(cdkOAuthServiceProvider).authorize(context);

  @override
  Future<void> oauthLogout(ProviderContainer container) =>
      container.read(cdkOAuthServiceProvider).logout();

  @override
  Widget buildBalanceCard({
    required bool isProcessing,
    required VoidCallback onDisable,
    required VoidCallback onReauthorize,
  }) => CdkBalanceCard(
    isProcessing: isProcessing,
    onDisable: onDisable,
    onReauthorize: onReauthorize,
  );
}

/// 写入服务开关状态。
Future<void> setMetaverseServiceEnabled(
  ProviderContainer container,
  String key,
  bool value,
) async {
  // 与服务自身缓存的是同一个 SharedPreferences 实例，测试里可被覆盖。
  final prefs = container.read(sharedPreferencesProvider);
  await prefs.setBool(key, value);
  container.invalidate(metaverseServicesProvider);
}
