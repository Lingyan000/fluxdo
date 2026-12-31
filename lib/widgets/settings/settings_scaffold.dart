part of 'settings_presentation.dart';

/// 设置目录带搜索框，自行组合可滚动的标题和内容。
typedef SettingsHeadingController = FluxLargeTitleController;

/// 设置详情与目录共享同一套标题。桌面窗口保留固定栏和分类导航。
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({
    super.key,
    required this.title,
    this.actions = const [],
    this.isSubpage = false,
    this.centerTitle,
    this.maxContentWidth,
    this.bottom,
    this.body,
    this.scrollBody,
  }) : assert((body == null) != (scrollBody == null));

  final String title;
  final List<Widget> actions;
  final bool isSubpage;
  final bool? centerTitle;

  /// 大标题与限宽后的设置列表使用相同的起点。
  final double? maxContentWidth;
  final PreferredSizeWidget? bottom;
  final Widget? body;
  final Widget Function(double topInset)? scrollBody;

  @override
  Widget build(BuildContext context) {
    if (SettingsPresentation.defaultContentWidthOf(context) != null ||
        SettingsDetailScope.maybeOf(context)?.dialogCategory != null) {
      return FluxScaffold(
        appBar: SettingsPresentation.appBar(
          context,
          title: title,
          actions: actions,
          bottom: bottom,
          centerTitle: centerTitle,
          isSubpage: isSubpage,
        ),
        body: body,
        scrollBody: scrollBody,
      );
    }
    return FluxLargeTitleScaffold(
      title: title,
      actions: actions,
      centerTitle: centerTitle,
      maxContentWidth: maxContentWidth,
      bottom: bottom,
      body: body,
      scrollBody: scrollBody,
    );
  }
}
