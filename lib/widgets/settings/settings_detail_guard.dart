import 'package:flutter/widgets.dart';

/// 设置目录切换分类会直接替换整个右栏栈，需先询问有草稿的详情页。
/// 单页返回仍由各自的 PopScope 处理。登记只在当前设置宿主内有效。
class SettingsDetailGuards {
  final _entries = <_SettingsDetailGuardState>{};

  Future<bool> canLeave() async {
    for (final entry in _entries.toList().reversed) {
      if (entry.mounted && !await entry.widget.onWillLeave()) return false;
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
      guards != oldWidget.guards ||
      dialogCategory != oldWidget.dialogCategory;
}

class SettingsDetailGuard extends StatefulWidget {
  const SettingsDetailGuard({
    super.key,
    required this.onWillLeave,
    required this.child,
  });

  final Future<bool> Function() onWillLeave;
  final Widget child;

  @override
  State<SettingsDetailGuard> createState() => _SettingsDetailGuardState();
}

class _SettingsDetailGuardState extends State<SettingsDetailGuard> {
  SettingsDetailGuards? _guards;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
  Widget build(BuildContext context) => widget.child;
}
