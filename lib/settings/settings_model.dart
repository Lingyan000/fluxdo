import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 分项说明只携带内容，统一由设置页排版。未指定概述时沿用列表说明。
typedef SettingsHelpData = ({String? summary, List<SettingsHelpItem> items});
typedef SettingsHelpItem = ({
  AppIconSpec? icon,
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

  /// 独立控件在桌面并排时的最小列宽。空间不足或文字放大时恢复纵排。
  final double? desktopColumnMinWidth;

  /// 可选的分组操作，例如在「主题」标题同行打开完整画廊。
  final Widget? trailing;

  /// 整组共用的简短说明。即时状态与风险提示仍由对应设置项展示。
  final String? footnote;

  const SettingsGroup({
    required this.title,
    required this.icon,
    required this.items,
    this.wrapInCard = true,
    this.desktopColumnMinWidth,
    this.trailing,
    this.footnote,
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

  /// 已移入说明或组合控件中的设置名称，仍可通过全局搜索定位。
  final List<String> searchTerms;

  /// 搜索始终使用原始说明。列表按说明的用途决定是否、以及在哪里展示。
  final SettingsDescriptionMode descriptionMode;

  /// 前置条件不满足时，整行及搜索结果一起隐藏。
  final bool Function(WidgetRef ref)? enabledWhen;

  const SettingsModel({
    required this.id,
    required this.title,
    this.subtitle,
    this.searchTerms = const [],
    this.descriptionMode = SettingsDescriptionMode.automatic,
    this.enabledWhen,
  });

  /// 搜索匹配
  bool matchesQuery(String query) {
    final q = query.toLowerCase();
    return title.toLowerCase().contains(q) ||
        (subtitle?.toLowerCase().contains(q) ?? false) ||
        searchTerms.any((term) => term.toLowerCase().contains(q));
  }

  /// 分组渲染前的可见性判断。
  ///
  /// 分段卡片组（FluxListGroup）按位置决定首尾大圆角，隐藏项必须在
  /// 组装 children 前过滤掉——否则隐藏项以零高占位占走组尾位置，可见的
  /// 最后一项拿不到大圆角。默认恒可见。
  bool isVisible(WidgetRef ref) => enabledWhen?.call(ref) ?? true;
}

enum SettingsDescriptionMode {
  /// 适合直接阅读的短说明，两行放不下时改由标题旁的问号打开。
  automatic,

  /// 标题或当前值已能说明用途，保留关键词供搜索。
  searchOnly,

  /// 补充说明仅在需要时打开，必要的短提示仍留在行内。
  helpOnly,

  /// 风险和操作条件需要在用户执行前可见。
  always,
}

/// 布尔开关
final class SwitchModel extends SettingsModel {
  final AppIconSpec icon;
  final bool Function(WidgetRef ref) getValue;
  final void Function(WidgetRef ref, bool value) onChanged;

  /// 说明过长时仍要显示的必要信息，例如副作用、隐私或状态提示。
  final String? compactSubtitle;

  /// 动态副标题:需要根据运行时状态变化时使用(如渲染兼容模式在
  /// 检测到崩溃后追加「建议开启」)。返回非 null 时覆盖 [subtitle];
  /// 不提供时行为与以前完全一致。
  final String? Function(WidgetRef ref)? subtitleBuilder;

  const SwitchModel({
    required super.id,
    required super.title,
    super.subtitle,
    super.searchTerms,
    required this.icon,
    required this.getValue,
    required this.onChanged,
    this.compactSubtitle,
    super.descriptionMode,
    super.enabledWhen,
    this.subtitleBuilder,
  });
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
    super.descriptionMode,
    required this.icon,
    required this.min,
    required this.max,
    this.valueSuffix,
    required this.getValue,
    required this.onChanged,
  });
}

/// 少量互斥选项。选项、当前值和更新行为共用同一个值类型。
/// 可将 null 作为明确选项，例如系统默认值；取消菜单不会触发更新。
final class ChoiceModel<T> extends SettingsModel {
  const ChoiceModel({
    required super.id,
    required super.title,
    super.subtitle,
    super.descriptionMode,
    required this.icon,
    required this.options,
    required this.getValue,
    required this._onChanged,
    this.compactLabels = const {},
    this.optionHelp = const {},
  });

  final AppIconSpec icon;
  final Map<T, String> options;
  final Map<T, String> compactLabels;

  /// 菜单与行尾共用选项名称。补充说明按选项顺序集中展示，仍可搜索。
  final Map<T, String> optionHelp;

  SettingsHelpData? get help {
    if (optionHelp.isEmpty) return null;
    final items = <SettingsHelpItem>[
      for (final entry in options.entries)
        if (optionHelp[entry.key] case final body? when body.isNotEmpty)
          (title: entry.value, body: body, icon: null, note: null),
    ];
    return items.isEmpty ? null : (summary: null, items: items);
  }

  final T Function(WidgetRef ref) getValue;
  final void Function(WidgetRef ref, T value) _onChanged;

  // 从异构设置列表取出后，以选项模型自身的值类型调用回调。
  void onChanged(WidgetRef ref, T value) => _onChanged(ref, value);

  @override
  bool matchesQuery(String query) {
    final q = query.toLowerCase();
    return super.matchesQuery(q) ||
        options.values.any((label) => label.toLowerCase().contains(q)) ||
        optionHelp.values.any((note) => note.toLowerCase().contains(q));
  }
}

/// 点击项（导航/弹出 Dialog）
final class ActionModel extends SettingsModel {
  final AppIconSpec icon;

  /// 跳至系统或外部应用时用对应图标取代站内导航箭头。
  final AppIconSpec? trailingIcon;

  /// 动态副标题（如当前 URL）
  final String? Function(WidgetRef ref)? getDynamicSubtitle;

  final void Function(BuildContext context, WidgetRef ref) onTap;

  const ActionModel({
    required super.id,
    required super.title,
    super.subtitle,
    super.descriptionMode,
    required this.icon,
    this.trailingIcon,
    this.getDynamicSubtitle,
    required this.onTap,
  });
}

/// 自定义 Widget（复杂 UI）
final class CustomModel extends SettingsModel {
  final Widget Function(BuildContext context, WidgetRef ref) builder;

  const CustomModel({
    required super.id,
    required super.title,
    super.subtitle,
    super.enabledWhen,
    required this.builder,
    super.searchTerms,
  });
}

/// 平台条件包装
final class PlatformConditionalModel extends SettingsModel {
  final SettingsModel inner;
  final bool Function() condition;

  PlatformConditionalModel({required this.inner, required this.condition})
    : super(id: inner.id, title: inner.title, subtitle: inner.subtitle);

  bool get shouldShow => condition();

  @override
  bool matchesQuery(String query) => inner.matchesQuery(query);

  @override
  bool isVisible(WidgetRef ref) => shouldShow && inner.isVisible(ref);
}
