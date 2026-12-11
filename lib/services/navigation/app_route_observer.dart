import 'package:material_ui/material_ui.dart';

import '../svg_image_cookies.dart';
import '../auth_session.dart';

final appRouteObserver = AppRouteObserver();

/// 同时向内层 Navigator 中的页面报告根栈顶变化，包括移除和替换路由。
class AppRouteObserver extends RouteObserver<ModalRoute<dynamic>> {
  final topRouteRevision = ValueNotifier<int>(0);

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    super.didChangeTop(topRoute, previousTopRoute);
    topRouteRevision.value++;
  }
}

/// 外部网页、内置浏览器或可能改变远端站点状态的页面路由标记。
///
/// 从此类路由返回下层页面时，会推进 [externalStateRevision] 并失效 SVG Cookie
/// 缓存，使下层（哪怕中间隔着普通应用内页面）可见的动态 SVG 消费一次后台静默更新；
/// 普通应用内页面（帖子、用户主页、设置、图片查看器等）往返不推进该代次，保持与
/// 浏览器 SPA 一致的运行期内存复用。
abstract interface class ExternalStatePageRoute {}

/// 通过 [RouteSettings.arguments] 标记普通路由为外部状态页（如登录 WebView / CF 验证页）。
class ExternalStateRoute {
  const ExternalStateRoute();
}

/// 外部状态变更代次：外部网页/登录/验证路由结束或应用从后台切回前台时自增。
///
/// 与 [SvgImageCookies.revision] 独立：下层页面即使被普通页面遮挡，在稍后回到栈顶
/// 或重新加载时也能据此消费一次后台静默校验，且普通应用内页面往返零开销。
final externalStateRevision = ValueNotifier<int>(0);

/// 广播外部站点状态或会话可能已发生变化。
void notifyExternalStateChanged({bool invalidateSvgCookies = true}) {
  if (invalidateSvgCookies) {
    SvgImageCookies.invalidate();
  }
  externalStateRevision.value++;
}

final _externalLifecycleObserver = _ExternalLifecycleObserver();
bool _externalLifecycleRegistered = false;

/// 注册进程级前后台生命周期观察者：无论当前停留在哪个普通页面，
/// 从后台恢复前台时都会推进 [externalStateRevision]，确保返回帖子后仍能静默刷新。
void ensureExternalLifecycleObserverRegistered() {
  if (_externalLifecycleRegistered) return;
  _externalLifecycleRegistered = true;
  WidgetsBinding.instance.addObserver(_externalLifecycleObserver);
}

class _ExternalLifecycleObserver extends WidgetsBindingObserver {
  bool _wasBackgrounded = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _wasBackgrounded = true;
    } else if (state == AppLifecycleState.resumed && _wasBackgrounded) {
      _wasBackgrounded = false;
      notifyExternalStateChanged();
    }
  }
}

/// 观察页面路由返回：外部状态路由关闭时推进 [externalStateRevision]，同时保留普通
/// 页面栈的 `didPopNext` 派发，让下层视图在回到栈顶时检查是否需消费待处理的外部更新。
final RouteObserver<PageRoute<dynamic>> contentPageRouteObserver =
    _ContentPageRouteObserver();

class _ContentPageRouteObserver extends RouteObserver<PageRoute<dynamic>> {
  static bool _isExternalStateRoute(Route<dynamic> route) =>
      route is ExternalStatePageRoute ||
      route.settings.arguments is ExternalStateRoute;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final external = _isExternalStateRoute(route);
    if (external) {
      notifyExternalStateChanged();
    }
    if (route is PageRoute && previousRoute is PageRoute) {
      super.didPop(route, previousRoute);
    }
  }
}

/// 仅展示同一份内容的图片查看器，不改变登录态或服务端数据。
class ImagePresentationRoute {
  ImagePresentationRoute();
  final int cookieRevision = SvgImageCookies.revision;
  final int generation = AuthSession().generation;
}
