import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 导航入口类型
enum NavEntryKind {
  /// 嵌入 IndexedStack 作为 tab，保留滚动位置 / 状态
  page,

  /// 点击时弹出快速面板（通知、私信 peek 等）—— 阶段 B 使用
  panel,

  /// 点击触发一次性动作（弹对话框、打开外链等）
  action,
}

/// 导航入口描述
///
/// 注册表 [NavEntryRegistry] 统一管理所有候选 entry；
/// 用户偏好 `bottomNavIds` 决定哪些出现在底栏以及顺序。
class NavEntry {
  const NavEntry({
    required this.id,
    required this.kind,
    required this.icon,
    required this.label,
    this.pageBuilder,
    this.available = true,
    this.description,
    this.lazy = false,
    this.onPanelTap,
    this.onAction,
    this.requiresLogin = false,
    this.locked = false,
    this.defaultInBottomNav = false,
    this.customIcon,
    this.iconBuilder,
  });

  /// 稳定 id（home / profile / bookmarks / history / drafts / ...）
  final String id;

  /// 动态入口暂不可用时保留编辑器中的配置，但不进入实际导航。
  final bool available;
  final String Function(BuildContext)? description;
  final bool lazy;

  /// 入口类型
  final NavEntryKind kind;

  /// 导航与编辑器共用一个图形，选中进度由导航控件提供。
  final AppIconSpec icon;

  /// 标签文案（依赖 l10n 所以通过 BuildContext 取）
  final String Function(BuildContext) label;

  /// [NavEntryKind.page] 使用：构造嵌入到 IndexedStack 的页面内容
  /// - [isActive] 表示这是否为当前活跃 tab，供页面内部按需响应（如懒加载引导）
  final Widget Function(BuildContext context, bool isActive)? pageBuilder;

  /// [NavEntryKind.panel] 使用：点击时弹出快速面板（不切 tab）
  final void Function(BuildContext context, WidgetRef ref)? onPanelTap;

  /// [NavEntryKind.action] 使用：点击后执行的动作
  final void Function(BuildContext context, WidgetRef ref)? onAction;

  /// 需要登录才可见 / 可添加
  final bool requiresLogin;

  /// 不可从底栏移除（home、profile 等必备入口）
  final bool locked;

  /// 首次使用 / 重置时是否自动加入底栏
  final bool defaultInBottomNav;

  /// 静态资源和默认图形都由导航与编辑器复用，跟随宿主的 IconTheme。
  final Widget? customIcon;
  Widget get baseIcon => customIcon ?? AppIcon(icon);

  /// 仅在实际导航中叠加实时徽章或替换为用户头像。
  final Widget Function(WidgetRef ref, bool selected, Widget icon)? iconBuilder;
}

/// 只解析可用入口，不改写偏好。缺失插件可在重新启用后恢复原位置。
List<NavEntry> resolveNavigationEntries(List<NavEntry> all, List<String> ids, {required bool loggedIn}) {
  final byId = {for (final entry in all) entry.id: entry};
  final seen = <String>{};
  return [
    for (final id in [...ids, ...all.where((e) => e.locked).map((e) => e.id)])
      if (byId[id] case final entry?)
        if (entry.available && (!entry.requiresLogin || loggedIn) && seen.add(id)) entry,
  ];
}

String pluginNavigationId(String pluginId, String pageId) =>
    'plugin:$pluginId:$pageId';
bool isPluginNavigationId(String id) => id.startsWith('plugin:');
