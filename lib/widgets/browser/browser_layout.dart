import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/responsive.dart';
import '../common/search_capsule.dart';

/// 地址编辑框与建议列表在宽屏上共用内容边界。
const browserAddressMaxWidth = 760.0;
const browserAddressGutter = 12.0;
const browserWideToolbarWidth = 840.0;
const browserStartColumnsWidth = 690.0;
const browserSidebarMinWindowWidth = 540.0;
const browserMobileToolbarHeight = 52.0;
const browserMobileAddressHeight = SearchCapsule.height;
const browserMobileBarHeight = 52.0;
const browserTabletToolbarHeight = 56.0;
const browserTabletTabHeight = 48.0;
const browserTabletButton = FluxSpacing.touchTarget;
const browserTabletGutter = 8.0;
const browserTabletAddressInset =
    browserTabletGutter + browserTabletButton * 4 + 8;

/// 横排标签与工具栏相接的完整轮廓。宽度包含两侧外弧，平板将画布上下翻转复用。
Path browserTabOutline(
  Size size, {
  required double corner,
  required double lip,
}) {
  final w = size.width;
  final h = size.height;
  final r = math.min(corner, math.min(w / 2 - lip, h - lip));
  final path = Path()..moveTo(0, h);
  void arc(double x, double y, double radius, double angle, double sweep) {
    if (radius > 0) {
      path.arcTo(
        Rect.fromCircle(center: Offset(x, y), radius: radius),
        angle,
        sweep,
        false,
      );
    }
  }

  // 两个外弧与主体一次填充，避免在非整数缩放下露出拼接细缝。
  arc(0, h - lip, lip, math.pi / 2, -math.pi / 2);
  path.lineTo(lip, r);
  arc(lip + r, r, r, math.pi, math.pi / 2);
  path.lineTo(w - lip - r, 0);
  arc(w - lip - r, r, r, -math.pi / 2, math.pi / 2);
  path.lineTo(w - lip, h - lip);
  arc(w, h - lip, lip, math.pi, -math.pi / 2);
  return path..close();
}

/// 分窗先看实际可用宽度。矮窗口保留单行顶栏，键盘只改变遮挡区域，不参与判断。
bool useTabletBrowser(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  final display = View.of(context).display;
  return size.width - MediaQuery.paddingOf(context).horizontal >=
          Breakpoints.mobile &&
      size.height >= 480 &&
      math.max(
            size.shortestSide,
            display.size.shortestSide / display.devicePixelRatio,
          ) >=
          Breakpoints.mobile;
}

/// 域名框和原位编辑动画共享起始尺寸。
double browserAddressWidth(double width, {required bool tablet}) =>
    (width -
            2 *
                (tablet
                    ? browserTabletAddressInset
                    : browserMobileAddressInset))
        .clamp(0.0, browserAddressMaxWidth);

/// 域名框和编辑动画共用两侧按钮与间距。
const browserMobileSideButton = FluxSpacing.touchTarget;
const browserMobileSidePadding = 5.0;
const browserMobileAddressGap = 3.0;
const browserMobileAddressInset =
    browserMobileSidePadding +
    browserMobileSideButton +
    browserMobileAddressGap;
const browserMobileToolbarMaxWidth =
    browserAddressMaxWidth + 2 * browserMobileAddressInset;

/// 下拉确认前，顶栏最多预览到这一步。
const browserSearchPreviewLimit = .56;

/// 只记住用户主动选择的布局。窗口过窄时临时收拢不会覆盖偏好。
class BrowserTabLayout {
  BrowserTabLayout(this._prefs)
    : sidebarWidth = _prefs.getDouble(_widthKey) ?? 212;

  static const _verticalKey = 'browser_tabs_vertical';
  static const _collapsedKey = 'browser_tabs_collapsed';
  static const _widthKey = 'browser_tabs_width';
  static const _listKey = 'browser_tabs_list';
  final SharedPreferences _prefs;

  bool get vertical => _prefs.getBool(_verticalKey) ?? false;
  set vertical(bool value) => _prefs.setBool(_verticalKey, value);
  bool get collapsed => _prefs.getBool(_collapsedKey) ?? false;
  set collapsed(bool value) => _prefs.setBool(_collapsedKey, value);
  bool get list => _prefs.getBool(_listKey) ?? false;
  set list(bool value) => _prefs.setBool(_listKey, value);

  // 拖动期间只更新布局，松手后才写入一次。
  double sidebarWidth;
  void saveWidth() => _prefs.setDouble(_widthKey, sidebarWidth);
}
