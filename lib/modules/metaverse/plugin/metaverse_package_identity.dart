import 'metaverse_plugin_installer.dart';
import 'metaverse_plugin_store.dart';

/// 已验证包与安装记录的身份连续性；不替代版本、数据迁移或权限范围检查。
/// 设计依据: docs/plugins/automatic-updates.md §发布者信任。
extension MetaversePackageIdentity on MetaversePluginPackage {
  bool hasSameSource(InstalledMetaversePlugin previous) =>
      manifest.id == previous.id && source == previous.source;

  bool hasContinuousSignature(InstalledMetaversePlugin previous) =>
      hasSameSource(previous) &&
      previous.publisherKey != null &&
      (signature?.fingerprint == previous.publisherKey ||
          signature?.previousFingerprint == previous.publisherKey);

  /// 手动审阅允许无签名来源首次签署，仍保留原选择与兼容数据。
  bool canRetainDataFrom(InstalledMetaversePlugin previous) =>
      hasSameSource(previous) &&
      (previous.publisherKey == null || hasContinuousSignature(previous));

  /// 自动更新不能代替用户批准首次签署，也不能丢失已有签名。
  bool canUpdateIdentityWithoutApproval(InstalledMetaversePlugin previous) =>
      hasSameSource(previous) &&
      ((previous.publisherKey == null && signature == null) ||
          hasContinuousSignature(previous));
}
