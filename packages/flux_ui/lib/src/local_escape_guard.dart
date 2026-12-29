import 'package:flutter/widgets.dart';

/// 通知宿主将焦点子树内的 Escape 留给局部操作，避免同时退出路由。
/// 实际消费按键的逻辑仍由子树内的焦点或快捷键处理器负责。
class LocalEscapeGuard extends StatelessWidget {
  const LocalEscapeGuard({
    super.key,
    required this.canHandle,
    required this.child,
  });

  final bool Function() canHandle;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
