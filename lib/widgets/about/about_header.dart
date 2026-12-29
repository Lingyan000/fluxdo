import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../l10n/s.dart';
import '../../services/update_service.dart';
import '../../theme/about_sky_palette.dart';
import '../settings/settings_presentation.dart';
import 'about_contributors.dart';

part 'about_sky.dart';
part 'about_logo.dart';

class AboutHeader extends StatefulWidget {
  const AboutHeader({
    super.key,
    required this.topInset,
    required this.desktopWidth,
    required this.scroll,
    required this.onProgress,
    required this.version,
    required this.onVersionTap,
    required this.onCopyVersion,
    required this.update,
    required this.onCheck,
    required this.onUpdate,
    required this.onContributors,
    required this.settings,
  });

  static const _cycle = Duration(milliseconds: 3200);

  final double topInset;
  final double? desktopWidth;
  final ScrollController scroll;
  final ValueChanged<double> onProgress;
  final String version;
  final VoidCallback onVersionTap;
  final VoidCallback onCopyVersion;
  final AsyncSnapshot<UpdateInfo> update;
  final VoidCallback? onCheck;
  final ValueChanged<UpdateInfo> onUpdate;
  final VoidCallback onContributors;
  final Widget settings;

  static double heightOf(BuildContext context) =>
      (MediaQuery.sizeOf(context).height * .56).clamp(380.0, 520.0);

  static double collapse(ScrollController scroll, double height) =>
      scroll.hasClients && scroll.position.hasPixels
      ? (scroll.offset / math.max(1.0, height)).clamp(0.0, 1.0)
      : 0;

  @override
  State<AboutHeader> createState() => _AboutHeaderState();
}

class _AboutHeaderState extends State<AboutHeader>
    with SingleTickerProviderStateMixin {
  late final _motion =
      AnimationController(vsync: this, duration: AboutHeader._cycle)
        ..addListener(_tickSky)
        ..addStatusListener(_next);
  final _word = TextPainter(textDirection: TextDirection.ltr);
  late AboutSkyPalette _palette;
  ui.FragmentShader? _shader;
  final _seconds = ValueNotifier(0.0);

  Future<void> _loadSky() async {
    try {
      final program = await ui.FragmentProgram.fromAsset(
        'shaders/about_sky.frag',
      );
      if (mounted) setState(() => _shader = program.fragmentShader());
    } catch (error) {
      debugPrint('关于页动态背景加载失败，使用渐变绘制：$error');
    }
  }

  // 头像按设备刷新率播放，整屏背景每秒最多更新 60 次。
  void _tickSky() {
    final time =
        (_cycles + _motion.value) * _motion.duration!.inMilliseconds / 1000;
    if (time - _seconds.value >= 1 / 60 - .0001) _seconds.value = time;
  }

  int _cycles = 0;
  int _index = 0;
  int _shapeIndex = 0;
  final _spacer = GlobalKey();
  double _height = 0;
  bool _measurePending = false;

  // 大字号或窄屏会让按钮换行，所有转场以页头实际滚动距离为准。
  void _measureHeader() {
    if (_measurePending || widget.desktopWidth != null) return;
    _measurePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measurePending = false;
      if (!mounted) return;
      final size = _spacer.currentContext?.size;
      if (size == null) return;
      final extent = size.height - widget.topInset;
      if ((_height - extent).abs() > .01) setState(() => _height = extent);
      _onScroll();
    });
  }

  void _onScroll() {
    if (widget.desktopWidth != null) return;
    widget.onProgress(AboutHeader.collapse(widget.scroll, _height));
  }

  @override
  void initState() {
    super.initState();
    _loadSky();
    widget.scroll.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = FluxTheme.of(context);
    _palette = AboutSkyPalette.resolve(theme.brightness, theme.colors.accent);
    if (_height == 0) _height = AboutHeader.heightOf(context) - widget.topInset;
    _measureHeader();
    final enabled =
        !isReducedMotionEnabled(context) &&
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    if (enabled == _motion.isAnimating) return;
    if (enabled) {
      _motion.forward();
    } else {
      _motion.stop();
    }
  }

  @override
  void didUpdateWidget(AboutHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scroll != widget.scroll) {
      oldWidget.scroll.removeListener(_onScroll);
      widget.scroll.addListener(_onScroll);
    }
    if (_height == 0) _height = AboutHeader.heightOf(context) - widget.topInset;
    _measureHeader();
  }

  Widget _fadeOnScroll(Interval interval, Widget child) => ListenableBuilder(
    listenable: widget.scroll,
    child: child,
    builder: (context, child) {
      final t = AboutHeader.collapse(widget.scroll, _height);
      final opacity = 1 - interval.transform(t);
      return IgnorePointer(
        ignoring: opacity == 0,
        child: Opacity(
          opacity: opacity,
          child: Transform.scale(scale: .95 + .05 * opacity, child: child),
        ),
      );
    },
  );

  void _next(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    // 列表仍需绘制背景，页头完全收起后跳过不可见头像的切换。
    _cycles++;
    if (widget.desktopWidth != null ||
        AboutHeader.collapse(widget.scroll, _height) < 1) {
      setState(() => _index++);
    }
    _motion.forward(from: 0);
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_onScroll);
    _shader?.dispose();
    _seconds.dispose();
    _word.dispose();
    _motion.dispose();
    super.dispose();
  }

  Widget _updateButton(BuildContext context, FluxThemeData theme) {
    final l = context.l10n;
    final ink = theme.colors.foreground;
    final page = theme.colors.page;
    final (label, icon, onPressed) = switch (widget.update) {
      AsyncSnapshot(connectionState: ConnectionState.waiting) => (
        l.about_checkingUpdate,
        FluxCircularProgress(size: 14, strokeWidth: 2, color: page),
        null,
      ),
      AsyncSnapshot(hasError: true) => (
        l.common_retry,
        AppIcon(AppIcons.reload, size: 18),
        widget.onCheck,
      ),
      AsyncSnapshot(data: final info?) when info.hasUpdate => (
        l.update_now,
        null,
        () => widget.onUpdate(info),
      ),
      AsyncSnapshot(hasData: true) => (
        l.about_latestVersion,
        null,
        widget.onCheck,
      ),
      _ => (l.about_checkUpdate, null, widget.onCheck),
    };
    return FluxButton(
      onPressed: onPressed,
      style: FluxButtonStyle.fixed(
        backgroundColor: ink,
        foregroundColor: page,
        // 检查期间只锁定点击，保留进度和文案的对比度。
        disabledBackgroundColor: ink,
        disabledForegroundColor: page,
      ),
      icon: icon,
      child: Semantics(
        liveRegion: true,
        onTapHint: widget.update.data?.hasUpdate == false
            ? l.about_checkUpdate
            : null,
        child: Text(label),
      ),
    );
  }

  // 横幅按内容增高。窄窗先把操作移到下一行，仍放不下时再拆开标志和字标。
  Widget _desktop(
    BuildContext context,
    double maxWidth,
    _SkyField field,
    Widget logo,
    Widget actions,
  ) {
    final theme = FluxTheme.of(context);
    final ink = theme.colors.foreground;
    final inset = SettingsPresentation.pageInsetOf(context);
    final identity = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            'FluxDO',
            style: theme.textTheme.displaySmall?.copyWith(
              fontWeight: FontWeight.w700,
              letterSpacing: -.4,
              fontSize: 34,
              height: 1.15,
              color: ink,
            ),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: FluxPressable(
                onTap: widget.onVersionTap,
                minimumTarget: 40,
                shape: const StadiumBorder(),
                child: Text(
                  'v${widget.version}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: ink.withValues(
                      alpha: MediaQuery.highContrastOf(context) ? 1 : .86,
                    ),
                  ),
                ),
              ),
            ),
            FluxIconButton(
              label: context.l10n.common_copy,
              onPressed: widget.onCopyVersion,
              icon: AppIcon(AppIcons.copy, size: 15),
            ),
          ],
        ),
      ],
    );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: ListView(
          controller: widget.scroll,
          padding: EdgeInsets.fromLTRB(
            inset,
            widget.topInset + 6,
            inset,
            MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            ClipRSuperellipse(
              borderRadius: theme.shapes.borderRadius(20),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: RepaintBoundary(child: CustomPaint(painter: field)),
                  ),
                  OverflowBar(
                    alignment: MainAxisAlignment.spaceBetween,
                    overflowAlignment: OverflowBarAlignment.center,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(width: 140, height: 156, child: logo),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(8, 18, 8, 8),
                            child: identity,
                          ),
                        ],
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 28,
                          vertical: 20,
                        ),
                        child: actions,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            SizedBox(height: SettingsPresentation.groupGapOf(context)),
            widget.settings,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l = context.l10n;
    final reduced = isReducedMotionEnabled(context);
    final desktopWidth = widget.desktopWidth;
    final field = _SkyField(
      shader: _shader,
      seconds: _seconds,
      theme: theme,
      palette: _palette,
    );
    final contrast = MediaQuery.highContrastOf(context);
    final dark = theme.brightness == Brightness.dark;
    final ink = theme.colors.foreground;
    final light = dark ? ink : theme.colorScheme.surfaceContainerLowest;

    final logo = FutureBuilder<List<String>>(
      future: aboutContributorsOf(context),
      builder: (context, snapshot) {
        final names = snapshot.data;
        final name = reduced || names == null || names.isEmpty
            ? null
            : names[_index % names.length];
        return _Logo(
          desktop: desktopWidth != null,
          motion: _motion,
          index: _index,
          name: name,
          shapeIndex: _shapeIndex,
          onTap: () => setState(() => _shapeIndex++),
        );
      },
    );
    final actions = Padding(
      padding: desktopWidth == null
          ? const EdgeInsets.symmetric(horizontal: 16)
          : EdgeInsets.zero,
      child: Wrap(
        alignment: WrapAlignment.center,
        runSpacing: 6,
        spacing: 12,
        children: [
          _updateButton(context, theme),
          FluxButton(
            onPressed: widget.onContributors,
            variant: FluxButtonVariant.tonal,
            style: FluxButtonStyle.fixed(
              backgroundColor: contrast
                  ? theme.colors.panel
                  : light.withValues(alpha: dark ? .14 : .54),
              foregroundColor: ink,
            ),
            icon: AppIcon(AppIcons.people, size: 18),
            child: Text(l.about_contributors),
          ),
        ],
      ),
    );
    if (desktopWidth != null) {
      return _desktop(context, desktopWidth, field, logo, actions);
    }
    final space = math.max(
      270.0,
      AboutHeader.heightOf(context) - widget.topInset,
    );
    const logoHeight = 128.0;
    final intro = widget.topInset + (space - 262) * .36;
    _word.text = TextSpan(
      text: 'FluxDO',
      style: theme.textTheme.displaySmall!.copyWith(
        fontSize: 50,
        height: 1,
        fontWeight: FontWeight.w700,
        letterSpacing: -.3,
        color: ink,
      ),
    );
    _word.layout();
    final version = FluxPressable(
      onTap: widget.onVersionTap,
      minimumTarget: 44,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        child: Text(
          'v${widget.version}',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: ink.withValues(alpha: contrast ? 1 : .76),
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // 小窗和横屏要能把首屏外的按钮滚进视口。
        final compact = constraints.maxHeight < intro + 360;
        final sky = _SkyPainter(
          field: field,
          word: _word,
          scroll: widget.scroll,
          extent: _height,
          logoY: intro + logoHeight / 2,
          compact: compact,
          blur:
              !contrast &&
              BlurSettingsScope.of(context).allowsBlur(highContrast: contrast),
        );

        final controls = Padding(
          padding: EdgeInsets.only(top: intro + 184, bottom: 24),
          child: Column(
            children: [
              compact
                  ? version
                  : _fadeOnScroll(const Interval(.05, .20), version),
              const SizedBox(height: 12),
              compact
                  ? actions
                  : _fadeOnScroll(const Interval(.02, .14), actions),
            ],
          ),
        );
        // 标志和操作区同属滚动视口，点按标志也能起手滚动。
        final header = Stack(
          alignment: Alignment.topCenter,
          children: [
            controls,
            Positioned(
              top: intro,
              left: 0,
              right: 0,
              height: logoHeight,
              child: compact
                  ? logo
                  : _fadeOnScroll(const Interval(.35, .50), logo),
            ),
          ],
        );
        return Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(child: CustomPaint(painter: sky)),
            ),
            ListView(
              controller: widget.scroll,
              padding: EdgeInsets.zero,
              children: [
                ConstrainedBox(
                  key: _spacer,
                  constraints: BoxConstraints(
                    minHeight: widget.topInset + space,
                  ),
                  child: compact
                      ? header
                      : ListenableBuilder(
                          listenable: widget.scroll,
                          builder: (context, child) => Transform.translate(
                            offset: Offset(0, widget.scroll.offset),
                            child: child,
                          ),
                          child: header,
                        ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: math.max(
                      0.0,
                      constraints.maxHeight - widget.topInset,
                    ),
                  ),
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: 12,
                      right: 12,
                      bottom: MediaQuery.paddingOf(context).bottom,
                    ),
                    child: widget.settings,
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
