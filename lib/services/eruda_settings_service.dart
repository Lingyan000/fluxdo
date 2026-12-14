import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Eruda 设备内 DevTools 开关。
///
/// 默认关闭。启用后由 WebViewSettings 加载独立的 Eruda 脚本，
/// 在新创建的页面中注入，不改变已打开的页面。
///
/// 主要用途: 在页面内直接查看网络 / 控制台 / 元素 / 资源等, 无需外部调试器。
///
/// 实现模式对齐 [WebViewAdapterSettingsService]。
class ErudaSettingsService {
  ErudaSettingsService._internal();

  static final ErudaSettingsService instance = ErudaSettingsService._internal();

  static const _enabledKey = 'eruda_enabled';

  /// 默认关闭。
  final ValueNotifier<bool> notifier = ValueNotifier(false);

  SharedPreferences? _prefs;

  bool get enabled => notifier.value;

  Future<void> initialize(SharedPreferences prefs) async {
    if (_prefs != null) return;
    _prefs = prefs;
    notifier.value = prefs.getBool(_enabledKey) ?? false;
  }

  Future<void> setEnabled(bool value) async {
    final prefs = _prefs;
    if (prefs == null) return;
    notifier.value = value;
    await prefs.setBool(_enabledKey, value);
  }
}
