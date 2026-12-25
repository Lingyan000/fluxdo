import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'theme_provider.dart' show sharedPreferencesProvider;

/// 应用设置共用的列表偏好，与账号和具体设置项无关。
final settingsDescriptionsProvider =
    NotifierProvider<SettingsDescriptionsNotifier, bool>(
      SettingsDescriptionsNotifier.new,
    );

class SettingsDescriptionsNotifier extends Notifier<bool> {
  static const _key = 'settings_show_descriptions';

  @override
  bool build() => ref.watch(sharedPreferencesProvider).getBool(_key) ?? false;

  Future<void> setVisible(bool visible) async {
    if (state == visible) return;
    state = visible;
    await ref.read(sharedPreferencesProvider).setBool(_key, visible);
  }
}
