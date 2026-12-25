import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'glass_capture.dart';
import 'glass_edge_painter.dart';
import 'glass_optical_border.dart';
import 'glass_settings.dart';
import 'glass_superellipse.dart';

/// 柔光玻璃材质配方。
///
/// 参数不对用户暴露:光学参数之间强耦合(折射带宽与圆角、色散与折射量、
/// 噪声与模糊),单独拉某一项很容易调出"塑料"或"油画"效果。按场景选
/// 配方,不要就地改数值。
///
/// 参考:https://github.com/AritxOnly/Hyper-PiliPlus
@immutable
class GlassRecipe {
  const GlassRecipe({
    required this.blurSigmaPx,
    required this.tintAlpha,
    this.tintDarkAlpha,
    required this.saturation,
    required this.brightness,
    required this.contrast,
    required this.refractionHeight,
    required this.refractionAmount,
    required this.depthEffect,
    required this.chromaticAberration,
    required this.highlightAlpha,
    required this.darkHighlightMultiplier,
    required this.noise,
    required this.fallbackEdgeWidth,
    required this.fallbackLightAlpha,
    required this.fallbackDarkAlpha,
  });

  /// 主模糊 sigma。单位是**物理像素**,用时需除以 dpr —— 写成逻辑像素
  /// 会在 dpr=3 的机器上模糊过量 3 倍。
  final double blurSigmaPx;

  /// 色罩不透明度(叠在模糊结果之上的灰阶色)
  final double tintAlpha;

  /// 深色前景通常是浅色文字，需要更厚的底罩抵挡亮背景。
  final double? tintDarkAlpha;
  double tintAlphaFor(bool isDark) =>
      isDark ? tintDarkAlpha ?? tintAlpha : tintAlpha;

  /// 饱和度/亮度/对比度。玻璃不只是模糊,还会轻微提升饱和度 ——
  /// 缺了这步背景透过来会发灰。
  final double saturation;
  final double brightness;
  final double contrast;

  /// 折射带宽度(逻辑像素):自边缘向内多少参与弯曲
  final double refractionHeight;

  /// 折射强度(逻辑像素):边缘最大采样偏移
  final double refractionAmount;

  /// 厚度感 0-1
  final double depthEffect;

  /// 色散(逻辑像素)
  final double chromaticAberration;

  /// 边缘高光 alpha(浅色模式基准值)
  final double highlightAlpha;

  /// 深色模式高光衰减系数 —— 深色下白边必须收得很狠,
  /// 否则胶囊像是"描了一圈荧光笔"
  final double darkHighlightMultiplier;

  /// 磨砂噪点强度。导航使用轻微去带噪，不以粗颗粒代替背景柔化。
  final double noise;

  /// 降级描边宽度与明暗两档 alpha(无 shader 时替代光学边缘光)
  final double fallbackEdgeWidth;
  final double fallbackLightAlpha;
  final double fallbackDarkAlpha;

  /// 色罩颜色：取主题自己的浮层中性色，浅色用最亮一级容器，深色用
  /// surfaceContainer。这两级的明度与调校时的中性灰（0.99 / 0.12）相当，
  /// 色相随主题，玻璃落在偏色页面上不会像从别的主题搬来的。不要换成
  /// 强调色或 primaryContainer 一类的彩色容器，会把玻璃染成彩色塑料板。
  static Color tintFor(ColorScheme scheme) =>
      scheme.brightness == Brightness.dark
      ? scheme.surfaceContainer
      : scheme.surfaceContainerLowest;

  /// 在同一个表面上连续改变材质，避免叠加两层背景模糊。
  static GlassRecipe lerp(GlassRecipe a, GlassRecipe b, double t) {
    if (t <= 0) return a;
    if (t >= 1) return b;
    double mix(double from, double to) => ui.lerpDouble(from, to, t)!;
    return GlassRecipe(
      blurSigmaPx: mix(a.blurSigmaPx, b.blurSigmaPx),
      tintAlpha: mix(a.tintAlpha, b.tintAlpha),
      tintDarkAlpha: mix(a.tintAlphaFor(true), b.tintAlphaFor(true)),
      saturation: mix(a.saturation, b.saturation),
      brightness: mix(a.brightness, b.brightness),
      contrast: mix(a.contrast, b.contrast),
      refractionHeight: mix(a.refractionHeight, b.refractionHeight),
      refractionAmount: mix(a.refractionAmount, b.refractionAmount),
      depthEffect: mix(a.depthEffect, b.depthEffect),
      chromaticAberration: mix(a.chromaticAberration, b.chromaticAberration),
      highlightAlpha: mix(a.highlightAlpha, b.highlightAlpha),
      darkHighlightMultiplier: mix(
        a.darkHighlightMultiplier,
        b.darkHighlightMultiplier,
      ),
      noise: mix(a.noise, b.noise),
      fallbackEdgeWidth: mix(a.fallbackEdgeWidth, b.fallbackEdgeWidth),
      fallbackLightAlpha: mix(a.fallbackLightAlpha, b.fallbackLightAlpha),
      fallbackDarkAlpha: mix(a.fallbackDarkAlpha, b.fallbackDarkAlpha),
    );
  }

  /// 悬浮导航胶囊。
  ///
  /// 背景细节柔化成色块，色罩保留透色；轮廓光独立绘制，不依赖
  /// 粗噪点或过大的折射量制造质感。
  static const navigation = GlassRecipe(
    blurSigmaPx: 14,
    tintAlpha: 0.32,
    saturation: 1.1025,
    brightness: 0.0,
    contrast: 1.0,
    refractionHeight: 12,
    refractionAmount: 8,
    depthEffect: 0.60,
    chromaticAberration: 0.45,
    highlightAlpha: 0.95,
    darkHighlightMultiplier: 0.20,
    noise: 0.012,
    fallbackEdgeWidth: 0.5,
    fallbackLightAlpha: 0.46,
    fallbackDarkAlpha: 0.08,
  );

  /// 覆盖正文的工具条：抑制底层字形，仍保留透色。
  static const toolbar = GlassRecipe(
    blurSigmaPx: 32,
    tintAlpha: 0.56,
    tintDarkAlpha: 0.70,
    saturation: 1.04,
    brightness: 0,
    contrast: 1,
    refractionHeight: 10,
    refractionAmount: 5,
    depthEffect: 0.35,
    chromaticAberration: 0.20,
    highlightAlpha: 0.70,
    darkHighlightMultiplier: 0.20,
    noise: 0.012,
    fallbackEdgeWidth: 0.5,
    fallbackLightAlpha: 0.40,
    fallbackDarkAlpha: 0.08,
  );

  /// 菜单与选择器：提高文字可读性，减弱色散和折射。
  static const menu = GlassRecipe(
    blurSigmaPx: 48,
    tintAlpha: 0.74,
    tintDarkAlpha: 0.80,
    saturation: 1,
    brightness: 0,
    contrast: 1,
    refractionHeight: 10,
    refractionAmount: 3,
    depthEffect: 0.25,
    chromaticAberration: 0.12,
    highlightAlpha: 0.55,
    darkHighlightMultiplier: 0.20,
    noise: 0.008,
    fallbackEdgeWidth: 0.5,
    fallbackLightAlpha: 0.36,
    fallbackDarkAlpha: 0.08,
  );

  /// 临时浮层(BottomSheet):重模糊,底下内容只留色块形状。
  /// 搭配 36dp 圆角使用。
  static const sheet = GlassRecipe(
    blurSigmaPx: 64,
    tintAlpha: 0.80,
    tintDarkAlpha: 0.86,
    saturation: 1.0,
    brightness: 0.0,
    contrast: 1.0,
    refractionHeight: 16,
    refractionAmount: 6,
    depthEffect: 0.30,
    chromaticAberration: 0.20,
    highlightAlpha: 0.72,
    darkHighlightMultiplier: 0.22,
    noise: 0.012,
    fallbackEdgeWidth: 0.5,
    fallbackLightAlpha: 0.46,
    fallbackDarkAlpha: 0.08,
  );

  /// 对话框：最强背景隔离，减少折射与噪点以突出确认内容。
  /// 搭配 40dp 圆角使用。
  static const dialog = GlassRecipe(
    blurSigmaPx: 80,
    tintAlpha: 0.86,
    tintDarkAlpha: 0.90,
    saturation: 1.0,
    brightness: 0.0,
    contrast: 1.0,
    refractionHeight: 16,
    refractionAmount: 4,
    depthEffect: 0.22,
    chromaticAberration: 0.12,
    highlightAlpha: 0.68,
    darkHighlightMultiplier: 0.22,
    noise: 0.008,
    fallbackEdgeWidth: 0.5,
    fallbackLightAlpha: 0.46,
    fallbackDarkAlpha: 0.08,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GlassRecipe &&
          other.blurSigmaPx == blurSigmaPx &&
          other.tintAlpha == tintAlpha &&
          other.tintDarkAlpha == tintDarkAlpha &&
          other.saturation == saturation &&
          other.brightness == brightness &&
          other.contrast == contrast &&
          other.refractionHeight == refractionHeight &&
          other.refractionAmount == refractionAmount &&
          other.depthEffect == depthEffect &&
          other.chromaticAberration == chromaticAberration &&
          other.highlightAlpha == highlightAlpha &&
          other.darkHighlightMultiplier == darkHighlightMultiplier &&
          other.noise == noise &&
          other.fallbackEdgeWidth == fallbackEdgeWidth &&
          other.fallbackLightAlpha == fallbackLightAlpha &&
          other.fallbackDarkAlpha == fallbackDarkAlpha;

  @override
  int get hashCode => Object.hash(
    blurSigmaPx,
    tintAlpha,
    tintDarkAlpha,
    saturation,
    brightness,
    contrast,
    refractionHeight,
    refractionAmount,
    depthEffect,
    chromaticAberration,
    highlightAlpha,
    darkHighlightMultiplier,
    noise,
    fallbackEdgeWidth,
    fallbackLightAlpha,
    fallbackDarkAlpha,
  );
}

/// 柔光玻璃表面。
///
/// 背景来自根部的 [GlassCaptureHost]：每帧统一截取一次玻璃背后的内容并
/// 缩小模糊，本组件按截取取样后折射（[GlassBackdrop]），不再逐块读取
/// 背景；用画笔 shader 绘制，Skia 与 Impeller 都可用。不在宿主里时退回
/// 一层背景模糊。
///
/// 本组件不做形状裁切或投影，由调用方限制可见范围。独立使用时默认提供
/// 细描边；外壳可通过 fallbackBorderRadius 委托本实例绘制降级边缘光。
class GlassSurface extends StatefulWidget {
  const GlassSurface({
    super.key,
    required this.recipe,
    required this.shape,
    this.opticalShape,
    this.tintColor,
    this.enabled = true,
    this.textureBackdrop = false,
    this.drawFallbackBorder = true,
    this.drawOpticalBorder = true,
    this.fallbackBorderRadius,
    this.child,
  });

  /// 后端是否支持光学材质。折射改为从截取图取样的画笔 shader，不再依赖
  /// Impeller 的 shader 滤镜，各平台都支持；描边切换仍须依据本实例实际
  /// 渲染路径（shader 加载完成前、失败时走降级）。
  static bool get opticalEdgeAvailable => true;

  /// 测试用：累计 [GlassSurface] build 次数，用于验证无关 MediaQuery 字段变更不触发重建。
  @visibleForTesting
  static int debugBuildCount = 0;

  /// 提前加载折射 shader。
  ///
  /// [ui.FragmentProgram.fromAsset] 虽然返回 Future，实际是在 microtask 里
  /// 同步调用引擎：UI 线程上读 shader 资产并交给渲染后端注册编译，首次可达
  /// 数百毫秒。首个玻璃组件出现时才加载，就会卡在它所在页面的入场动画里
  /// （如完整编辑器的工具岛）。在空闲时调用本方法提前加载，之后的实例直接
  /// 取缓存；后端不支持或已加载时什么都不做。
  static void precacheProgram() {
    if (!opticalEdgeAvailable) return;
    _GlassSurfaceState._loadProgram();
  }

  /// 场景配方,见 [GlassRecipe.navigation] / [GlassRecipe.sheet] /
  /// [GlassRecipe.dialog]
  final GlassRecipe recipe;

  /// shader 支持四角等大的 [RoundedSuperellipseBorder]，并兼容圆弧形状。
  /// 非对称或椭圆半径使用降级路径。
  final ShapeBorder shape;

  /// 形变表面的透镜采样轮廓。底色仍严格使用 [shape]，由外层按同一路径裁切；
  /// 变形期间可用规则圆角近似采样，避免切换材质造成闪变。
  final ShapeBorder? opticalShape;

  /// 色罩颜色覆盖。默认为 null,用主题的浮层中性色
  /// ([GlassRecipe.tintFor]) —— 不要随手传强调色,会把中性
  /// 玻璃染成彩色塑料板。
  final Color? tintColor;

  /// 关闭时直接走实色(无模糊无折射),供"省电/低端机/用户关闭"使用
  final bool enabled;

  /// 下层是正在合成的 Flutter 纹理时，在当前帧的局部区域直接应用滤镜。
  /// 需要完整折射但后端不支持 shader 滤镜时，调用方应继续提供小图。
  final bool textureBackdrop;

  static bool canFilterTexture(BuildContext context) =>
      ui.ImageFilter.isShaderFilterSupported ||
      !GlassSettingsScope.of(context).allowsOptics(
        shaderSupported: opticalEdgeAvailable,
        highContrast: MediaQuery.maybeHighContrastOf(context) ?? false,
      );

  /// 外壳自绘边缘光时关闭，避免均匀描边与方向性描边叠加。
  final bool drawFallbackBorder;

  /// 自绘形变边缘时关闭，防止规则透镜描边露出实际轮廓。
  final bool drawOpticalBorder;

  /// 外壳的方向性降级描边半径。由本实例按实际路径绘制，避免加载中或
  /// shader 加载失败时，外壳误判 GPU 能力而漏掉描边。
  final double? fallbackBorderRadius;

  final Widget? child;

  @override
  State<GlassSurface> createState() => _GlassSurfaceState();
}

class _GlassSurfaceState extends State<GlassSurface> {
  // 进程内只加载一次,所有玻璃实例共享
  static ui.FragmentProgram? _cachedProgram;
  static Future<ui.FragmentProgram?>? _loading;
  static bool _loggedPath = false;

  ui.FragmentProgram? _program;
  ui.FragmentShader? _textureShader;

  @override
  void dispose() {
    _textureShader?.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ensureProgram();
  }

  @override
  void didUpdateWidget(GlassSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) _ensureProgram();
  }

  bool _loadRequested = false;

  void _ensureProgram() {
    final settings = GlassSettingsScope.of(context);
    if (!settings.allowsOptics(
          shaderSupported: GlassSurface.opticalEdgeAvailable,
          highContrast: MediaQuery.maybeHighContrastOf(context) ?? false,
          locallyEnabled: widget.enabled,
        ) ||
        _program != null ||
        _loadRequested) {
      return;
    }
    _loadRequested = true;
    final cached = _cachedProgram;
    if (cached != null) {
      _program = cached;
      return;
    }
    _loadProgram().then((program) {
      if (program != null && mounted) setState(() => _program = program);
    });
  }

  /// 进程内只加载一次，所有玻璃实例与 [GlassSurface.precacheProgram] 共享
  static Future<ui.FragmentProgram?> _loadProgram() {
    final cached = _cachedProgram;
    if (cached != null) return Future.value(cached);
    return _loading ??=
        ui.FragmentProgram.fromAsset(
          'packages/common_ui/shaders/glass_surface.frag',
        ).then<ui.FragmentProgram?>(
          (program) {
            _cachedProgram = program;
            _logPathOnce('折射玻璃 shader 已激活');
            return program;
          },
          // 资产缺失(如改过 .frag 忘了冷启动重建)→ 留在降级路径,不红屏
          onError: (Object e, StackTrace s) {
            _logPathOnce('shader 加载失败,走降级(改过 .frag 需冷启动重建): $e');
            return null;
          },
        );
  }

  static void _logPathOnce(String msg) {
    if (_loggedPath) return;
    _loggedPath = true;
    debugPrint('[GlassSurface] $msg');
  }

  /// 从 shape 取圆角半径(逻辑像素)。胶囊返回 null 表示"用半高"。
  double? _cornerRadiusOf(ShapeBorder shape) {
    if (shape is StadiumBorder) return null;
    if (shape is RoundedRectangleBorder) {
      return shape.borderRadius.resolve(Directionality.of(context)).topLeft.x;
    }
    if (shape is RoundedSuperellipseBorder) {
      final radius = shape.borderRadius
          .resolve(Directionality.of(context))
          .topLeft
          .x;
      return radius;
    }
    return null;
  }

  bool _shapeSupported(ShapeBorder shape) {
    if (shape is StadiumBorder) return true;
    final BorderRadiusGeometry borderRadius;
    if (shape is RoundedSuperellipseBorder) {
      borderRadius = shape.borderRadius;
    } else if (shape is RoundedRectangleBorder) {
      borderRadius = shape.borderRadius;
    } else {
      return false;
    }
    final radii = borderRadius.resolve(Directionality.of(context));
    final radius = radii.topLeft;
    return radius.x == radius.y &&
        radii.topRight == radius &&
        radii.bottomLeft == radius &&
        radii.bottomRight == radius;
  }

  /// 给形状叠描边。ShapeBorder 没有通用 copyWith,需按具体类型分支;
  /// 未知形状原样返回(宁可没描边,不能抄错形状)。
  ShapeBorder _shapeWithSide(ShapeBorder shape, BorderSide side) {
    if (shape is StadiumBorder) return shape.copyWith(side: side);
    if (shape is RoundedRectangleBorder) return shape.copyWith(side: side);
    if (shape is RoundedSuperellipseBorder) return shape.copyWith(side: side);
    return shape;
  }

  @override
  Widget build(BuildContext context) {
    assert(() {
      GlassSurface.debugBuildCount++;
      return true;
    }());
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final recipe = widget.recipe;
    final tint = widget.tintColor ?? GlassRecipe.tintFor(theme.colorScheme);

    final settings = GlassSettingsScope.of(context);
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final enabled = settings.allowsBlur(
      highContrast: highContrast,
      locallyEnabled: widget.enabled,
    );
    final program = _program;
    final useShader =
        program != null &&
        (!widget.textureBackdrop || ui.ImageFilter.isShaderFilterSupported) &&
        settings.allowsOptics(
          shaderSupported: GlassSurface.opticalEdgeAvailable,
          highContrast: highContrast,
          locallyEnabled: widget.enabled,
        ) &&
        _shapeSupported(widget.opticalShape ?? widget.shape);

    // 前景始终留在同一个槽位；异步加载或切换模糊时只替换背景，不能
    // 重新挂载编辑器、焦点和导航动画。由前景布局尺寸约束背景，而不是
    // 用父级的松约束上限猜玻璃高度。
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: !enabled
              ? DecoratedBox(
                  decoration: ShapeDecoration(
                    shape: widget.shape,
                    color: tint.withValues(alpha: 1),
                  ),
                )
              : useShader
              ? _shaderBackground(context, program, tint, recipe, isDark)
              : _buildFallback(context, tint, recipe, isDark),
        ),
        widget.child ?? const SizedBox.shrink(),
        if (useShader && widget.drawOpticalBorder)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: GlassOpticalBorder(
                  radius:
                      _cornerRadiusOf(widget.opticalShape ?? widget.shape) ??
                      double.infinity,
                  isDark: isDark,
                  strength: recipe.highlightAlpha,
                ),
              ),
            ),
          ),
        if (!useShader && widget.fallbackBorderRadius != null)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: GlassEdgePainter(
                  radius: widget.fallbackBorderRadius!,
                  isDark: isDark,
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 光学材质：截取背景上折射，再叠主题色罩
  Widget _shaderBackground(
    BuildContext context,
    ui.FragmentProgram program,
    Color tint,
    GlassRecipe recipe,
    bool isDark,
  ) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final opticalShape = widget.opticalShape ?? widget.shape;
    final cornerRadius = _cornerRadiusOf(opticalShape);
    final superellipse = opticalShape is RoundedSuperellipseBorder;
    return Stack(
      fit: StackFit.expand,
      children: [
        _backdrop(
          blurSigma: recipe.blurSigmaPx / dpr,
          program: program,
          bend: recipe.refractionAmount + recipe.chromaticAberration,
          optics: _GlassOpticalUniformSpec(
            dpr: dpr,
            cornerRadius: cornerRadius,
            superellipse: superellipse,
            refractionHeight: recipe.refractionHeight,
            refractionAmount: recipe.refractionAmount,
            depthEffect: recipe.depthEffect,
            chromaticAberration: recipe.chromaticAberration,
            noise: recipe.noise,
            saturation: recipe.saturation,
            brightness: recipe.brightness,
            contrast: recipe.contrast,
          ),
        ),
        DecoratedBox(
          decoration: ShapeDecoration(
            shape: widget.shape,
            color: tint.withValues(alpha: recipe.tintAlphaFor(isDark)),
          ),
        ),
      ],
    );
  }

  Widget _backdrop({
    required double blurSigma,
    ui.FragmentProgram? program,
    _GlassOpticalUniformSpec? optics,
    double bend = 0,
  }) {
    if (!widget.textureBackdrop) {
      return GlassBackdrop(
        blurSigma: blurSigma,
        program: program,
        opticalUniformProvider: optics,
        bend: bend,
      );
    }
    final blur = ui.ImageFilter.blur(
      sigmaX: blurSigma,
      sigmaY: blurSigma,
      tileMode: TileMode.clamp,
    );
    Widget child = const SizedBox.expand();
    if (program != null && optics != null) {
      final shader = _textureShader ??= program.fragmentShader();
      child = LayoutBuilder(
        builder: (_, constraints) {
          final size = constraints.biggest;
          final dpr = optics.dpr;
          // 滤镜的图像和尺寸由引擎传入。输入与输出共享局部物理像素坐标，
          // 其余光学参数与截取底图使用同一份配方和轮廓。
          final values = <double>[
            0, 0, 1 / dpr, 1 / dpr, // u_frame
            0, 0, 1 / dpr, 1 / dpr, // u_sample
            .5, .5, size.width * dpr - .5, size.height * dpr - .5, // u_clamp
            ...optics.resolve(size),
          ];
          for (var i = 0; i < values.length; i++) {
            shader.setFloat(i + 2, values[i]);
          }
          return ClipRect(
            child: BackdropFilter(
              filter: ui.ImageFilter.shader(
                shader,
                filterQuality: FilterQuality.low,
              ),
              child: const SizedBox.expand(),
            ),
          );
        },
      );
    }
    return ClipRect(
      child: BackdropFilter(filter: blur, child: child),
    );
  }

  /// 降级:均匀模糊 + 色罩 + 实描边。
  ///
  /// 没有 shader 时用一条描边替代光学边缘光,勾出胶囊轮廓。
  Widget _buildFallback(
    BuildContext context,
    Color tint,
    GlassRecipe recipe,
    bool isDark,
  ) {
    // 必须取当前组件所在视图的 DPR，不能拿进程的第一个视图。
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final blurLogical = recipe.blurSigmaPx / dpr;
    final edgeAlpha = isDark
        ? recipe.fallbackDarkAlpha
        : recipe.fallbackLightAlpha;
    // 描边颜色跟高光灰阶走(白),上浓下淡 —— 模拟迎光面
    final edgeColor = const Color(0xFFFFFFFF).withValues(alpha: edgeAlpha);
    return Stack(
      fit: StackFit.expand,
      children: [
        _backdrop(blurSigma: blurLogical),
        DecoratedBox(
          decoration: ShapeDecoration(
            shape:
                widget.drawFallbackBorder && widget.fallbackBorderRadius == null
                ? _shapeWithSide(
                    widget.shape,
                    BorderSide(
                      width: recipe.fallbackEdgeWidth,
                      color: edgeColor,
                    ),
                  )
                : widget.shape,
            // 降级没有折射与边缘光可撑玻璃感,色罩略加厚补偿
            color: tint.withValues(
              alpha: (recipe.tintAlphaFor(isDark) + 0.08).clamp(0.0, 1.0),
            ),
          ),
          child: const SizedBox.expand(),
        ),
      ],
    );
  }
}

/// 具备值相等语义的玻璃光学 uniform 配置对象。
///
/// 替代原匿名闭包传入 [GlassBackdrop]，避免父级重建时因闭包引用变化触发无谓重绘。
@immutable
class _GlassOpticalUniformSpec extends GlassOpticalUniformProvider {
  const _GlassOpticalUniformSpec({
    required this.dpr,
    required this.cornerRadius,
    required this.superellipse,
    required this.refractionHeight,
    required this.refractionAmount,
    required this.depthEffect,
    required this.chromaticAberration,
    required this.noise,
    required this.saturation,
    required this.brightness,
    required this.contrast,
  });

  final double dpr;
  final double? cornerRadius;
  final bool superellipse;
  final double refractionHeight;
  final double refractionAmount;
  final double depthEffect;
  final double chromaticAberration;
  final double noise;
  final double saturation;
  final double brightness;
  final double contrast;

  /// shader 在取样映射之后的 uniform（顺序见 glass_surface.frag）：
  /// u_dpr / u_rect / u_radius / 折射带、折射量、深度、色散 / 高光 /
  /// 噪点 / 饱和度、亮度、对比度 / 超椭圆开关与两段 octant
  @override
  List<double> resolve(Size size) {
    // 窄高光由色罩上方的光学轮廓统一负责；shader 不重复加白边。
    // 高光颜色取白：用黑边会让深色玻璃显脏
    const highlightAlpha = 0.0;
    const highlightGray = 1.0;
    final radiusLogical = cornerRadius ?? size.height / 2;
    final radius = radiusLogical.clamp(0.0, size.shortestSide / 2) * dpr;
    return [
      dpr,
      size.width * dpr,
      size.height * dpr,
      radiusLogical * dpr,
      refractionHeight * dpr,
      refractionAmount * dpr,
      depthEffect,
      chromaticAberration * dpr,
      highlightAlpha,
      highlightGray,
      noise,
      saturation,
      brightness,
      contrast,
      superellipse ? 1 : 0,
      ...glassSuperellipseOctant(size.width * dpr / 2, radius),
      ...glassSuperellipseOctant(size.height * dpr / 2, radius),
    ];
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _GlassOpticalUniformSpec &&
          other.dpr == dpr &&
          other.cornerRadius == cornerRadius &&
          other.superellipse == superellipse &&
          other.refractionHeight == refractionHeight &&
          other.refractionAmount == refractionAmount &&
          other.depthEffect == depthEffect &&
          other.chromaticAberration == chromaticAberration &&
          other.noise == noise &&
          other.saturation == saturation &&
          other.brightness == brightness &&
          other.contrast == contrast;

  @override
  int get hashCode => Object.hash(
    dpr,
    cornerRadius,
    superellipse,
    refractionHeight,
    refractionAmount,
    depthEffect,
    chromaticAberration,
    noise,
    saturation,
    brightness,
    contrast,
  );
}
