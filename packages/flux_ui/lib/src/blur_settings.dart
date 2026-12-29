import 'package:flutter/widgets.dart';

/// 背景模糊与表面阴影分别由用户偏好和主题控制。
@immutable
class BlurSettings {
  const BlurSettings({this.enabled = true, this.shadows = true});

  final bool enabled;
  final bool shadows;

  bool allowsBlur({required bool highContrast, bool locallyEnabled = true}) =>
      enabled && locallyEnabled && !highContrast;

  @override
  bool operator ==(Object other) =>
      other is BlurSettings &&
      enabled == other.enabled &&
      shadows == other.shadows;

  @override
  int get hashCode => Object.hash(enabled, shadows);
}

/// 放在导航器上方，让页面、浮层和预览使用同一策略。
class BlurSettingsScope extends InheritedWidget {
  const BlurSettingsScope({
    super.key,
    required this.settings,
    required super.child,
  });

  final BlurSettings settings;

  static BlurSettings of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<BlurSettingsScope>()
          ?.settings ??
      const BlurSettings();

  @override
  bool updateShouldNotify(BlurSettingsScope oldWidget) =>
      settings != oldWidget.settings;
}
