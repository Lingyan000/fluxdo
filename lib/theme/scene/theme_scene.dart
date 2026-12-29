import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

part 'sky.dart';
part 'festivals.dart';
part 'panorama.dart';
part 'panorama_festivals.dart';
part 'snowfall.dart';
part 'scene_cache.dart';

/// 顶栏原画的四个色阶。底色始终由当前主题提供，原画只在顶部渐显。
class _Palette {
  const _Palette(this.sky, this.haze, this.light, this.ink);

  final int sky;
  final int haze;
  final int light;
  final int ink;
}

/// 日常场景由纹理选择，节日场景按日历中的 id 匹配。
enum ThemeScene {
  galaxy.daily(
    _Palette(0xffdcdef9, 0xffb2c2fa, 0xfffffaff, 0xff554ac5),
    _Palette(0xff0a1128, 0xff29386e, 0xff90baff, 0xffe4eeff),
  ),
  cumulus.daily(
    _Palette(0xffbfdefb, 0xffa2cff8, 0xffdcffff, 0xffffffff),
    _Palette(0xff0d1e38, 0xff315d92, 0xff8ecbfa, 0xffc7defd),
  ),
  spring(
    _Palette(0xffffdbc9, 0xffff8a57, 0xffde411e, 0xffb1271d),
    _Palette(0xff511522, 0xffc32637, 0xffffb74d, 0xffffe3a1),
  ),
  lantern(
    _Palette(0xfffbd8c7, 0xffff944d, 0xfffb801a, 0xffbd401f),
    _Palette(0xff441729, 0xffba433d, 0xffff9745, 0xffffe1a2),
  ),
  dragonboat(
    _Palette(0xffcce5d6, 0xff7acb9b, 0xff81bb64, 0xff29674e),
    _Palette(0xff0c302c, 0xff348778, 0xffd2e193, 0xffd8efaa),
  ),
  qixi(
    _Palette(0xffddcef3, 0xffdb93db, 0xffdd91d5, 0xff7b499b),
    _Palette(0xff261944, 0xff744b9d, 0xffef92ca, 0xffffdfec),
  ),
  midautumn(
    _Palette(0xffc1d6f4, 0xffa397af, 0xffffffe4, 0xffab680f),
    _Palette(0xff142444, 0xff556eae, 0xffffdb89, 0xfffff8ce),
  ),
  chongyang(
    _Palette(0xfff5dfb2, 0xffeaae69, 0xffffc957, 0xffa15d22),
    _Palette(0xff42271a, 0xffb8752b, 0xfff5b151, 0xfff9d57e),
  ),
  laba(
    _Palette(0xffefd3bd, 0xffeb9067, 0xffe79463, 0xff92402b),
    _Palette(0xff38201a, 0xffab572c, 0xfff4ae6f, 0xffffd6a0),
  ),
  winter(
    _Palette(0xffc7dcef, 0xff89bbdf, 0xffc1e1ff, 0xff426f9a),
    _Palette(0xff14273b, 0xff466c8c, 0xffaecef0, 0xffddecff),
  );

  const ThemeScene(this._light, this._dark) : isFestival = true;
  const ThemeScene.daily(this._light, this._dark) : isFestival = false;

  final _Palette _light;
  final _Palette _dark;
  final bool isFestival;

  static final festivals = values.where((s) => s.isFestival).asNameMap();
}

/// 首页和分栏有主景锚点，手机普通页面使用贯穿整个顶栏的远景。
enum ThemeSceneView { home, panorama, thumbnail }

/// 顶栏只绘制一次静态画面。缩略图缩放整个画布，正常窗口只扩展留白和远景。
class ThemeScenePainter extends CustomPainter {
  const ThemeScenePainter({
    required this.scene,
    required this.surface,
    required this.dark,
    required this.top,
    required this.view,
    this.devicePixelRatio,
    this.masterEnd,
    this.leading = 0,
  });

  final ThemeScene scene;
  final Color surface;
  final bool dark;
  final double top;
  final ThemeSceneView view;

  /// 屏幕按实际像素缓存。未指定输出密度的画布保持矢量绘制。
  final double? devicePixelRatio;
  final double? masterEnd;
  final double leading;

  static const double height = 72;

  // 重绘判断与跨页面复用必须依赖同一组参数，尺寸另外由布局决定。
  Record get _configuration =>
      (scene, surface, dark, top, view, masterEnd, leading, devicePixelRatio);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final scale = view == ThemeSceneView.thumbnail
        ? math.min(size.width / 390, size.height / height)
        : 1.0;
    final band = Rect.fromLTWH(0, 0, size.width, top + height * scale);
    // 底栏等遮挡层也会拿到整页画布，裁剪区之外无需生成顶栏。
    if (!canvas.getLocalClipBounds().overlaps(band)) return;
    if (devicePixelRatio != null &&
        _SceneCache.instance.draw(canvas, this, band, scale)) {
      return;
    }
    _paintBand(canvas, band, scale);
  }

  void _paintBand(Canvas canvas, Rect band, double scale) {
    final width = band.width / scale;
    canvas.save();
    canvas.clipRect(band);
    canvas.translate(0, top);
    canvas.scale(scale);
    final sky = _Sky(canvas, width, dark, scene, masterEnd, leading);
    if (view == ThemeSceneView.panorama) {
      sky.paintPanorama(surface, top);
    } else {
      sky.paint(surface, top);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ThemeScenePainter old) =>
      _configuration != old._configuration;
}
