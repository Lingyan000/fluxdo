import 'package:flutter/widgets.dart';

/// 外壳默认保护原始插件内容；页面级组件注册后自行消费底部安全区，
/// 使操作栏背景能延伸至手势区。注册仅影响当前外壳，不改变上层页面。
class MetaversePageInsets extends InheritedWidget {
  const MetaversePageInsets({
    super.key,
    required this.claim,
    required super.child,
  });
  final void Function(Object owner, bool active) claim;

  static MetaversePageInsets? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MetaversePageInsets>();

  @override
  bool updateShouldNotify(MetaversePageInsets oldWidget) =>
      claim != oldWidget.claim;
}

class MetaverseInsetFrame extends StatefulWidget {
  const MetaverseInsetFrame({super.key, required this.child});
  final Widget child;
  @override
  State<MetaverseInsetFrame> createState() => _InsetFrameState();
}

class _InsetFrameState extends State<MetaverseInsetFrame> {
  final _owners = <Object>{};
  bool _claimed = false;
  bool _scheduled = false;
  void _claim(Object owner, bool active) {
    if (active) {
      _owners.add(owner);
    } else {
      _owners.remove(owner);
    }
    if (_scheduled || !mounted) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted && _claimed != _owners.isNotEmpty) {
        setState(() => _claimed = _owners.isNotEmpty);
      }
    });
  }

  @override
  Widget build(BuildContext context) => MetaversePageInsets(
    claim: _claim,
    child: SafeArea(top: false, bottom: !_claimed, child: widget.child),
  );
}
