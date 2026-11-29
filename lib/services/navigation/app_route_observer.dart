import 'package:material_ui/material_ui.dart';

import '../svg_image_cookies.dart';
import '../auth_session.dart';

final RouteObserver<ModalRoute<dynamic>> appRouteObserver =
    RouteObserver<ModalRoute<dynamic>>();

/// 只观察页面遮挡与返回；菜单、对话框、底部弹层不触发内容重新获取。
final RouteObserver<PageRoute<dynamic>> contentPageRouteObserver =
    _ContentPageRouteObserver();

class _ContentPageRouteObserver extends RouteObserver<PageRoute<dynamic>> {
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route.settings.arguments case ImagePresentationRoute presentation
        when presentation.cookieRevision == SvgImageCookies.revision &&
            presentation.generation == AuthSession().generation) {
      return;
    }
    if (route is PageRoute && previousRoute is PageRoute) {
      SvgImageCookies.invalidate();
    }
    super.didPop(route, previousRoute);
  }
}

/// 仅展示同一份内容的图片查看器，不改变登录态或服务端数据。
class ImagePresentationRoute {
  ImagePresentationRoute();
  final int cookieRevision = SvgImageCookies.revision;
  final int generation = AuthSession().generation;
}
