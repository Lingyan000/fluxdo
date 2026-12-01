import 'package:flutter/widgets.dart';

/// 主动刷新图片时穿过正文的子树缓存，保留阅读位置和现有画面。
class ImageRefreshScope extends InheritedNotifier<ValueNotifier<int>> {
  const ImageRefreshScope({
    super.key,
    required ValueNotifier<int> revision,
    required super.child,
  }) : super(notifier: revision);

  static int of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ImageRefreshScope>()
          ?.notifier
          ?.value ??
      0;

  static Object? sessionOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ImageRefreshScope>()?.notifier;
}

/// 同一次阅读的不同展示入口共享内容身份，随阅读页面释放。
class SvgPresentationScope extends InheritedWidget {
  const SvgPresentationScope({
    super.key,
    required this.session,
    this.revision = 0,
    required super.child,
  });
  final Object session;
  final int revision;

  static int revisionOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SvgPresentationScope>()
          ?.revision ??
      ImageRefreshScope.of(context);

  static Object of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SvgPresentationScope>()?.session ??
      ImageRefreshScope.sessionOf(context) ??
      ModalRoute.of(context) ??
      context;

  @override
  bool updateShouldNotify(SvgPresentationScope oldWidget) =>
      !identical(session, oldWidget.session) || revision != oldWidget.revision;
}
