import 'package:flutter/widgets.dart';

/// 设置目录切换分类会直接替换整个右栏栈，需先询问有草稿的详情页。
/// 单页返回仍由各自的 PopScope 处理。登记只在当前设置宿主内有效。
class SettingsDetailGuards {
  final _entries = <_SettingsDetailGuardState>{};

  /// 仅在快捷键返回时使用。关闭整窗和切换分类仍只检查未保存的草稿。
  bool cancelSearch() {
    for (final entry in _entries) {
      final cancel = entry.widget.onCancelSearch;
      if (cancel != null && entry._route?.isCurrent == true) {
        cancel();
        return true;
      }
    }
    return false;
  }

  Future<bool> canLeave() async {
    for (final entry in _entries.toList().reversed) {
      if (!entry.mounted) continue;
      final check = entry.widget.onWillLeave;
      if (check != null && !await check()) return false;
    }
    return true;
  }
}

/// 跟随内栏导航器，向详情页提供当前分类与草稿退出检查。
class SettingsDetailScope extends InheritedWidget {
  const SettingsDetailScope({
    super.key,
    required this.guards,
    this.dialogCategory,
    required super.child,
  });

  final SettingsDetailGuards guards;

  /// 双栏弹窗的当前分类。搜索直达子页时，返回分类首页无需退出弹窗。
  final ({String name, VoidCallback open})? dialogCategory;

  static SettingsDetailScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsDetailScope>();

  @override
  bool updateShouldNotify(SettingsDetailScope oldWidget) =>
      guards != oldWidget.guards || dialogCategory != oldWidget.dialogCategory;
}

class SettingsDetailGuard extends StatefulWidget {
  const SettingsDetailGuard({
    super.key,
    required Future<bool> Function() this.onWillLeave,
    required this.child,
  }) : onCancelSearch = null;

  const SettingsDetailGuard.search({
    super.key,
    required VoidCallback this.onCancelSearch,
    required this.child,
  }) : onWillLeave = null;

  final Future<bool> Function()? onWillLeave;
  final VoidCallback? onCancelSearch;
  final Widget child;

  @override
  State<SettingsDetailGuard> createState() => _SettingsDetailGuardState();
}

class _SettingsDetailGuardState extends State<SettingsDetailGuard> {
  SettingsDetailGuards? _guards;
  ModalRoute<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    final guards = SettingsDetailScope.maybeOf(context)?.guards;
    if (_guards == guards) return;
    _guards?._entries.remove(this);
    _guards = guards;
    _guards?._entries.add(this);
  }

  @override
  void dispose() {
    _guards?._entries.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cancel = widget.onCancelSearch;
    if (cancel == null) return widget.child;
    // 逐级进入的子页会先收到内栏路由的返回。
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) cancel();
      },
      child: widget.child,
    );
  }
}
