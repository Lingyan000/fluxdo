import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 长按说明只携带内容，统一由设置页排版。未指定概述时沿用列表说明。
typedef SettingsHelpData = ({String? summary, List<SettingsHelpItem> items});
typedef SettingsHelpItem = ({
  AppIconSpec icon,
  String title,
  String body,
  String? note,
});

/// 设置项分组
class SettingsGroup {
  final String title;
  final AppIconSpec icon;
  final List<SettingsModel> items;

  /// 是否用 Card 包裹 items，默认 true。
  /// 对于自定义布局的 section（如主题色网格、图标选择器），设为 false。
  final bool wrapInCard;

  /// 可选的分组操作，例如在「主题」标题同行打开完整画廊。
  final Widget? trailing;

  const SettingsGroup({
    required this.title,
    required this.icon,
    required this.items,
    this.wrapInCard = true,
    this.trailing,
  });
}

/// 设置项基类（sealed）
sealed class SettingsModel {
  /// 唯一标识，用于搜索定位高亮
  final String id;

  /// 搜索标题
  final String title;

  /// 搜索副标题
  final String? subtitle;

  const SettingsModel({required this.id, required this.title, this.subtitle});

  /// 搜索匹配
  bool matchesQuery(String query) {
    final q = query.toLowerCase();
    return title.toLowerCase().contains(q) ||
        (subtitle?.toLowerCase().contains(q) ?? false);
  }

  /// 分组渲染前的可见性判断。
  ///
  /// 分段卡片组（SegmentedCardGroup）按位置决定首尾大圆角，隐藏项必须在
  /// 组装 children 前过滤掉——否则隐藏项以零高占位占走组尾位置，可见的
  /// 最后一项拿不到大圆角。默认恒可见。
  bool isVisible(WidgetRef ref) => true;
}

/// 布尔开关
final class SwitchModel extends SettingsModel {
  final AppIconSpec icon;
  final bool Function(WidgetRef ref) getValue;
  final void Function(WidgetRef ref, bool value) onChanged;

  /// 精简模式仍要显示的必要信息，例如副作用、隐私或状态提示。
  final String? compactSubtitle;

  /// 动态风险和操作条件等在两种模式下都要完整显示。
  final bool alwaysShowSubtitle;

  /// 依赖前置开关:返回 false 时本项整行隐藏(如「即时渲染」依赖
  /// 「富文本编辑器」开启才有意义,前置关闭时展示无意义)。null = 恒显示。
  final bool Function(WidgetRef ref)? enabledWhen;

  /// 动态副标题:需要根据运行时状态变化时使用(如渲染兼容模式在
  /// 检测到崩溃后追加「建议开启」)。返回非 null 时覆盖 [subtitle];
  /// 不提供时行为与以前完全一致。
  final String? Function(WidgetRef ref)? subtitleBuilder;

  const SwitchModel({
    required super.id,
    required super.title,
    super.subtitle,
    required this.icon,
    required this.getValue,
    required this.onChanged,
    this.compactSubtitle,
    this.alwaysShowSubtitle = false,
    this.enabledWhen,
    this.subtitleBuilder,
  });

  @override
  bool isVisible(WidgetRef ref) => enabledWhen?.call(ref) ?? true;
}

/// 浮点滑块（字体缩放等）
final class DoubleSliderModel extends SettingsModel {
  final AppIconSpec icon;
  final double min;
  final double max;
  final int divisions;
  final String Function(double value) labelBuilder;
  final double Function(WidgetRef ref) getValue;
  final void Function(WidgetRef ref, double value) onChanged;
  final void Function(WidgetRef ref)? onReset;
  final String? previewText;

  const DoubleSliderModel({
    required super.id,
    required super.title,
    super.subtitle,
    required this.icon,
    required this.min,
    required this.max,
    required this.divisions,
    required this.labelBuilder,
    required this.getValue,
    required this.onChanged,
    this.onReset,
    this.previewText,
  });
}

/// 整数滑块（速率限制等）
final class IntSliderModel extends SettingsModel {
  final AppIconSpec icon;
  final int min;
  final int max;
  final String? valueSuffix;
  final int Function(WidgetRef ref) getValue;
  final void Function(WidgetRef ref, int value) onChanged;

  const IntSliderModel({
    required super.id,
    required super.title,
    super.subtitle,
    required this.icon,
    required this.min,
    required this.max,
    this.valueSuffix,
    required this.getValue,
    required this.onChanged,
  });
}

/// 少量互斥选项。选项、当前值和更新行为共用同一个值类型。
final class ChoiceModel<T extends Object> extends SettingsModel {
  const ChoiceModel({
    required super.id,
    required super.title,
    super.subtitle,
    required this.icon,
    required this.options,
    required this.getValue,
    required this._onChanged,
    this.compactLabels = const {},
  });

  final AppIconSpec icon;
  final Map<T, String> options;
  final Map<T, String> compactLabels;
  final T Function(WidgetRef ref) getValue;
  final void Function(WidgetRef ref, T value) _onChanged;

  // 从异构设置列表取出后，以选项模型自身的值类型调用回调。
  void onChanged(WidgetRef ref, T value) => _onChanged(ref, value);
}

/// 点击项（导航/弹出 Dialog）
final class ActionModel extends SettingsModel {
  final AppIconSpec icon;

  /// 是否允许副标题按内容自然换行。
  ///
  /// 默认单行截断——[getDynamicSubtitle] 常用来显示当前值（URL、计数），
  /// 那类内容换行反而撑乱列表。只有静态说明文字长到一行放不下时才开。
  final bool wrapSubtitle;

  /// 动态副标题（如当前 URL）
  final String? Function(WidgetRef ref)? getDynamicSubtitle;

  final void Function(BuildContext context, WidgetRef ref) onTap;

  const ActionModel({
    required super.id,
    required super.title,
    super.subtitle,
    required this.icon,
    this.wrapSubtitle = false,
    this.getDynamicSubtitle,
    required this.onTap,
  });
}

/// 自定义 Widget（复杂 UI）
final class CustomModel extends SettingsModel {
  /// 组合控件内部的设置名称，供页内和全局搜索匹配。
  final List<String> searchTerms;

  final Widget Function(BuildContext context, WidgetRef ref) builder;

  const CustomModel({
    required super.id,
    required super.title,
    super.subtitle,
    required this.builder,
    this.searchTerms = const [],
  });

  @override
  bool matchesQuery(String query) =>
      super.matchesQuery(query) ||
      searchTerms.any(
        (term) => term.toLowerCase().contains(query.toLowerCase()),
      );
}

/// 平台条件包装
final class PlatformConditionalModel extends SettingsModel {
  final SettingsModel inner;
  final bool Function() condition;

  PlatformConditionalModel({required this.inner, required this.condition})
    : super(id: inner.id, title: inner.title, subtitle: inner.subtitle);

  bool get shouldShow => condition();

  @override
  bool isVisible(WidgetRef ref) => shouldShow && inner.isVisible(ref);
}
