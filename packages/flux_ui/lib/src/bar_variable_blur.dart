import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'flux_theme.dart';
import 'flux_blur_surface.dart';

/// 贴顶栏或局部合成面板的背景，前景由宿主独立绘制。
///
/// 宿主负责判断着色器支持情况，并提供等于 [width]、[height] 的紧约束。
/// 高度包含系统状态区，栏下需允许 [extensionBelow] 的绘制溢出。
class BarVariableBlur extends StatefulWidget {
  const BarVariableBlur({
    super.key,
    required this.height,
    required this.width,
    required this.program,
    this.applyTint = true,
    this.tint,
    this.radius,
    this.opacity = 1,
  }) : assert(height > 0 && width > 0);

  final double height;
  final double width;
  final ui.FragmentProgram program;

  /// 测量纹理尺寸时需要直接读出滤镜写入的颜色。
  final bool applyTint;

  /// 宿主为固定核、可变核提供相同的遮色。独立渲染时从主题读取。
  final Color? tint;
  final BorderRadiusGeometry? radius;
  final double opacity;

  static const fadeAbove = 18.0;
  static const extensionBelow = 8.0;

  // 固定核在这个区间淡出，可变核则在同一区间内收窄取样半径。
  static const detailSpan = 24.0;

  /// 局部合成所需的原图物理行数。仅末段的核有机会越过输出下沿。
  static int sampleRows(double height, double dpr) {
    final profile = _BlurProfile(height, dpr);
    // 与着色器 convolve 的截断距离一致，为浮点舍入和双线性采样保留两行。
    const support = 2.75;
    final end = profile.end.ceil();
    final start = math.max(0, end - (profile.peak * support).ceil() - 2);
    var rows = end;
    for (var y = start; y < end; y++) {
      final reach = (profile.maxSigmaAt(y + .5) * support).ceil();
      rows = math.max(rows, y + 1 + reach);
    }
    return rows + 2;
  }

  static Future<ui.FragmentProgram> load() => ui.FragmentProgram.fromAsset(
    'packages/flux_ui/shaders/bar_variable_blur.frag',
  );

  /// 在独立画布上预热各阶段共用的程序。宿主选择空闲时机并复用返回的 Future。
  static Future<ui.FragmentProgram> prepare() async {
    final program = await load();
    const side = 8;
    const bounds = Rect.fromLTWH(0, 0, 8, 8);
    final recorder = ui.PictureRecorder();
    final shader = program.fragmentShader();
    ui.Picture? picture;
    try {
      final block = Paint();
      final filter = _pass(
        shader,
        mode: 0,
        peak: 2,
        span: bounds.height,
        detailSpan: side.toDouble(),
        composed: true,
        end: bounds.height,
        width: bounds.width,
        curve: 1,
        spans: (0, 0, 0),
      );
      ui.Canvas(recorder, bounds)
        ..saveLayer(bounds, Paint()..imageFilter = filter)
        ..drawRect(bounds, block)
        ..restore();
      picture = recorder.endRecording();
      // 等待离屏栅格化完成再释放着色器。不访问窗口，也不读取像素。
      final image = await picture.toImage(side, side);
      image.dispose();
      return program;
    } finally {
      if (recorder.isRecording) recorder.endRecording().dispose();
      picture?.dispose();
      shader.dispose();
    }
  }

  @override
  State<BarVariableBlur> createState() => _BarVariableBlurState();
}

class _BarVariableBlurState extends State<BarVariableBlur> {
  // 先在根层取得原始背景。直接在离屏卷积层内首次取样只能读到透明底。
  final _bandKey = BackdropKey();
  ui.FragmentShader? _source;
  ui.FragmentShader? _vertical;
  ui.FragmentShader? _horizontal;
  ui.FragmentShader? _restore;
  Widget? _layers;

  void _release() {
    _source?.dispose();
    _source = null;
    _vertical?.dispose();
    _horizontal?.dispose();
    _restore?.dispose();
    _vertical = _horizontal = _restore = null;
  }

  @override
  void didUpdateWidget(BarVariableBlur oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.program != widget.program) {
      _release();
      _layers = null;
    } else if (oldWidget.applyTint != widget.applyTint ||
        oldWidget.radius != widget.radius ||
        oldWidget.opacity != widget.opacity ||
        oldWidget.tint != widget.tint ||
        oldWidget.width != widget.width ||
        oldWidget.height != widget.height) {
      _layers = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _layers = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  // 背景随场景合成而变化。尺寸、主题和像素密度不变时复用滤镜与布局。
  @override
  Widget build(BuildContext context) => _layers ??= _buildLayers(context);

  Widget _buildLayers(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final profile = _BlurProfile(widget.height, dpr);
    final end = profile.end;
    final width = (widget.width * dpr).roundToDouble();
    final spans = _rowSpans(profile);
    // 压缩数据与末行之间至少留出一个纹素，避免双线性采样串色。
    final rows = end.ceil() - 15 * spans.$1 - 7 * spans.$2 - 2 * spans.$3;
    final compressed = rows + 2 <= end;

    ui.ImageFilter pass(ui.FragmentShader shader, double mode) => _pass(
      shader,
      mode: mode,
      peak: profile.peak,
      span: profile.span,
      detailSpan: BarVariableBlur.detailSpan * dpr,
      composed: !compressed,
      end: end,
      width: width,
      curve: profile.curve,
      spans: spans,
      opacity: widget.opacity,
    );

    final vertical = pass(_vertical ??= widget.program.fragmentShader(), 0);
    final horizontal = pass(_horizontal ??= widget.program.fragmentShader(), 1);
    final restore = pass(_restore ??= widget.program.fragmentShader(), 2);
    final Widget result;
    if (compressed) {
      result = _compressedLayers(
        source: pass(_source ??= widget.program.fragmentShader(), 3),
        vertical: vertical,
        horizontal: horizontal,
        restore: restore,
        height: rows / dpr,
        lastRow: (end.floor() - 1) / dpr,
      );
    } else {
      // 极矮的栏没有足够的空闲行，直接在原尺寸内完成三遍滤镜。
      result = BackdropFilter(
        filter: vertical,
        child: BackdropFilter(
          filter: ui.ImageFilter.compose(inner: horizontal, outer: restore),
          blendMode: BlendMode.src,
          child: const SizedBox.expand(),
        ),
      );
    }
    final tint = widget.applyTint
        ? widget.tint ?? BarTint.colorFor(FluxTheme.of(context))
        : null;
    final background = CustomPaint(
      foregroundPainter: tint != null
          ? BarTint(
              tint.withValues(alpha: tint.a * widget.opacity),
              widget.height,
            )
          : null,
      child: result,
    );
    return IgnorePointer(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            bottom: -BarVariableBlur.extensionBelow,
            // 原生视图会把同一个顶栏裁成多个合成面。遮色只按顶栏的
            // 逻辑坐标画一次，不能按各个合成面的局部像素行重新起算。
            child: widget.radius == null
                ? ClipRect(child: background)
                : ClipRSuperellipse(
                    borderRadius: widget.radius!,
                    child: background,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _compressedLayers({
    required ui.ImageFilter source,
    required ui.ImageFilter vertical,
    required ui.ImageFilter horizontal,
    required ui.ImageFilter restore,
    required double height,
    required double lastRow,
  }) {
    Widget backdrop(ui.ImageFilter filter) => BackdropFilter(
      backdropGroupKey: _bandKey,
      filter: filter,
      child: const SizedBox.expand(),
    );
    final convolution = Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: height,
      child: ClipRect(
        child: ImageFiltered(
          imageFilter: horizontal,
          child: backdrop(vertical),
        ),
      ),
    );
    // 末行只用于保留还原层的完整输出范围。局部画布会移动取样原点，
    // 因此即使读到这一行也必须保持透明。
    final extent = Positioned.fill(
      top: lastRow,
      child: const CustomPaint(painter: _RestoreExtent()),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          top: lastRow,
          child: ClipRect(child: backdrop(source)),
        ),
        ImageFiltered(
          imageFilter: restore,
          child: Stack(fit: StackFit.expand, children: [extent, convolution]),
        ),
      ],
    );
  }
}

class _RestoreExtent extends CustomPainter {
  const _RestoreExtent();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..blendMode = BlendMode.clear);
  }

  @override
  bool shouldRepaint(_RestoreExtent oldDelegate) => false;
}

ui.ImageFilter _pass(
  ui.FragmentShader shader, {
  required double mode,
  required double peak,
  required double span,
  required double end,
  required double detailSpan,
  required bool composed,
  required double width,
  required double curve,
  required (double, double, double) spans,
  double opacity = 1,
}) {
  // 引擎写入前两个值（输入纹理尺寸），其后按着色器声明顺序传参。
  shader
    ..setFloat(2, peak)
    ..setFloat(3, span)
    ..setFloat(4, end)
    ..setFloat(5, mode)
    ..setFloat(6, width)
    ..setFloat(7, composed ? 1 : 0)
    ..setFloat(8, curve)
    ..setFloat(9, spans.$1)
    ..setFloat(10, spans.$2)
    ..setFloat(11, spans.$3)
    ..setFloat(12, detailSpan)
    ..setFloat(13, opacity);
  return ui.ImageFilter.shader(shader, filterQuality: FilterQuality.low);
}

/// 固定与可变半径模糊共用同一条遮色曲线。
class BarTint extends CustomPainter {
  const BarTint(this.tint, this.height);
  final Color tint;
  final double height;

  static Color colorFor(FluxThemeData theme) =>
      theme.colors.blurTint.withValues(
        alpha: FluxBlurRecipe.toolbar.tintAlphaFor(
          theme.brightness == Brightness.dark,
        ),
      );

  // 只限制渐变顶栏的遮色。普通工具栏、编辑器等仍使用材质原有的浓度。
  static const _stops = [0.0, .25, .5, .75, .9, 1.0];
  static const _alpha = [.60, .55, .48, .35, .12, 0.0];

  @override
  void paint(Canvas canvas, Size size) {
    // 取整条栏的逻辑高度，局部原生叠层、平移和渐隐尾端共用同一个原点。
    final peak = math.min(tint.a, _alpha.first);
    if (peak == 0) return;
    final gradient = ui.Gradient.linear(
      Offset.zero,
      Offset(0, height + BarVariableBlur.extensionBelow),
      [for (final a in _alpha) tint.withValues(alpha: peak * a / _alpha.first)],
      _stops,
    );
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..isAntiAlias = false
        ..shader = gradient,
    );
    gradient.dispose();
  }

  @override
  bool shouldRepaint(BarTint oldDelegate) =>
      oldDelegate.tint != tint || oldDelegate.height != height;
}

// 原图取样边界与中间纹理压缩共用半径曲线。下沿对齐正文，高栏只延长足量模糊区。
class _BlurProfile {
  _BlurProfile(double height, double dpr)
    : peak = math.min(FluxBlurRecipe.toolbar.blurSigmaPx, 14.0 * dpr),
      end = (height + BarVariableBlur.extensionBelow) * dpr,
      _distance = 56.0 * dpr,
      _detailSpan = BarVariableBlur.detailSpan * dpr;

  final double peak;
  final double end;
  final double _distance;
  final double _detailSpan;
  late final span = math.min(end, 2 * _distance);
  late final curve = span / _distance;

  // 局部取样按原始半径预留，边缘收窄只会减少实际读取范围。
  double maxSigmaAt(double row) {
    final t = ((end - row) / span).clamp(0.0, 1.0);
    final r = t * (curve + (1 - curve) * t);
    final u = r * (2 - r);
    return peak * u * u * (3 - 2 * u);
  }

  // 与着色器的卷积半径保持一致，避免过早把小半径的内容降采样。
  double sigmaAt(double row) {
    final sigma = maxSigmaAt(row);
    final distance = end - row;
    final t = ((distance / _detailSpan - .5) / .75).clamp(0.0, 1.0);
    return ui.lerpDouble(
      math.min(sigma, distance * .098),
      sigma,
      t * t * (3 - 2 * t),
    )!;
  }
}

// 每个分辨率只保存完整的采样间隔。交界处两行各自保存，不在两种列宽间插值。
// 与着色器使用相同的物理像素中心，只有尺寸或主题更新时才计算一次。
(double, double, double) _rowSpans(_BlurProfile profile) {
  var row = 0;
  double count(int step, double threshold) {
    final first = row;
    while (row + step + .5 < profile.end) {
      if (profile.sigmaAt(row + step + .5) < threshold) break;
      row += step;
    }
    final intervals = (row - first) ~/ step;
    row++;
    return intervals.toDouble();
  }

  return (count(16, 24), count(8, 12), count(3, 3));
}
