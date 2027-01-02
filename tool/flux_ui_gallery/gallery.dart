import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, setEquals;
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/scheduler.dart' show timeDilation;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:fluxdo/theme/render_host.dart';
import 'package:fluxdo/theme/seed_palette.dart';

import 'performance.dart';

part 'samples.dart';
part 'comparison.dart';
part 'excerpt.dart';
part 'excerpt_landscape.dart';
part 'selection.dart';
part 'comparison_paint.dart';
part 'controls.dart';
part 'spring_chart.dart';
part 'adaptive.dart';

enum _Viewport {
  fluid(null, null),
  phone(Size(390, 844), TargetPlatform.android),
  tablet(Size(800, 1100), TargetPlatform.iOS),
  desktop(Size(1200, 800), TargetPlatform.windows);

  const _Viewport(this.size, this.platform);
  final Size? size;
  final TargetPlatform? platform;

  String label(Translations l) => switch (this) {
    fluid => l.gallery_fit,
    phone => l.gallery_phone,
    tablet => l.gallery_tablet,
    desktop => l.gallery_desktop,
  };
}

enum _Mode { normal, disabled, loading }

enum _Corners {
  standard(FluxShapes()),
  small(FluxShapes(max: 8)),
  square(FluxShapes(max: 0));

  const _Corners(this.shapes);
  final FluxShapes shapes;
}

class FluxGallery extends StatefulWidget {
  const FluxGallery({super.key});

  @override
  State<FluxGallery> createState() => _FluxGalleryState();
}

class _FluxGalleryState extends State<FluxGallery> {
  static FluxThemeData _theme(Brightness brightness) => FluxThemeData.standard(
    colorScheme: buildSeedPalette(
      seedColor: FluxSwatches.teal,
      brightness: brightness,
    ),
  );
  static final _light = _theme(Brightness.light);
  static final _dark = _theme(Brightness.dark);
  bool _isDark = false;

  @override
  Widget build(BuildContext context) => AppWindow(
    debugShowCheckedModeBanner: false,
    title: 'Flux UI Gallery',
    builder: (context, child) => AppRenderHost(child: child!),
    locale: TranslationProvider.of(context).flutterLocale,
    supportedLocales: AppLocaleUtils.supportedLocales,
    theme: _light,
    darkTheme: _dark,
    themeMode: _isDark ? FluxThemeMode.dark : FluxThemeMode.light,
    home: _Workspace(
      dark: _isDark,
      changeTheme: () => setState(() => _isDark = !_isDark),
    ),
  );
}

/// 弹层与控件共用模拟视口及其缩放变换，保持命中区域和可用空间一致。
class _PreviewNavigator extends StatefulWidget {
  const _PreviewNavigator({required this.child});
  final _Examples child;

  @override
  State<_PreviewNavigator> createState() => _PreviewNavigatorState();
}

class _PreviewNavigatorState extends State<_PreviewNavigator> {
  final _key = GlobalKey<NavigatorState>();

  @override
  void didUpdateWidget(_PreviewNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.child.sample != oldWidget.child.sample ||
        widget.child.mode != oldWidget.child.mode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _key.currentState?.popUntil((route) => route.isFirst);
      });
    }
  }

  @override
  Widget build(BuildContext context) => NavigatorPopHandler<Object?>(
    onPopWithResult: (value) => _key.currentState?.pop(value),
    child: HeroControllerScope.none(
      child: Navigator(
        key: _key,
        pages: [_PreviewPage(widget.child)],
        onDidRemovePage: (_) {},
      ),
    ),
  );
}

class _PreviewPage extends Page<void> {
  const _PreviewPage(this.child);
  final Widget child;

  @override
  Route<void> createRoute(BuildContext context) => InteractionPageRoute<void>(
    settings: this,
    builder: (context) =>
        (ModalRoute.settingsOf(context)! as _PreviewPage).child,
  );
}

class _Workspace extends StatefulWidget {
  const _Workspace({required this.dark, required this.changeTheme});
  final bool dark;
  final VoidCallback changeTheme;

  @override
  State<_Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<_Workspace> {
  bool? _showInspector;
  final _originalSpeed = timeDilation;
  _Sample _sample = _Sample.overview;
  _Viewport _viewport = _Viewport.fluid;
  _Mode _mode = _Mode.normal;
  _Corners _corners = _Corners.standard;
  TargetPlatform? _platform;
  FluxInput? _input;
  FluxDensity? _density;
  bool _rotated = false;
  double _fontScale = 1;
  bool _reduced = false;
  bool _fit = true;
  int _slowdown = 1;
  int _generation = 0;

  @override
  void dispose() {
    timeDilation = _originalSpeed;
    super.dispose();
  }

  void _reset() => setState(() {
    _generation++;
    _viewport = _Viewport.fluid;
    _mode = _Mode.normal;
    _platform = null;
    _input = null;
    _density = null;
    _rotated = false;
    _fontScale = 1;
    _corners = _Corners.standard;
    _fit = true;
    _reduced = false;
    _slowdown = 1;
    timeDilation = _originalSpeed;
  });

  void _select(_Sample sample) {
    setState(() {
      _showInspector = null;
      _sample = sample;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final scheme = FluxTheme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, bounds) {
        final showNav = bounds.maxWidth >= 820;
        final showTools = bounds.maxWidth >= 1120;
        final nav = _Catalog(selected: _sample, onChanged: _select);
        final tools = _Inspector(
          mode: _mode,
          onMode: (v) => setState(() => _mode = v),
          corners: _corners,
          onCorners: (v) => setState(() => _corners = v),
          density: _density,
          onDensity: (v) => setState(() => _density = v),
          fontScale: _fontScale,
          onScale: (v) => setState(() => _fontScale = v),
          reduced: _reduced,
          onReduced: (v) => setState(() => _reduced = v),
          slowdown: _slowdown,
          onSpeed: (v) => setState(() {
            _slowdown = v;
            timeDilation = _originalSpeed * v;
          }),
        );
        final devices = _Selector(
          value: _viewport,
          values: _Viewport.values,
          label: (v) => v.label(l),
          onChanged: (v) => setState(() {
            _viewport = v;
            _fit = true;
            _rotated = false;
          }),
        );
        final panel = switch (_showInspector) {
          true when !showTools => tools,
          false when !showNav => nav,
          _ => null,
        };
        void close() => setState(() => _showInspector = null);
        return PopScope(
          canPop: panel == null,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) close();
          },
          child: FluxScaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeFocus(
                  excluding: panel != null,
                  child: SafeArea(
                    child: Column(
                      children: [
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: showNav ? 20 : 4,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              if (!showNav)
                                FluxIconButton(
                                  label: l.gallery_catalog,
                                  onPressed: () =>
                                      setState(() => _showInspector = false),
                                  icon: AppIcon(AppIcons.menu, size: 21),
                                ),
                              const Expanded(child: _Brand()),
                              if (showNav) SizedBox(width: 372, child: devices),
                              if (showNav) const Spacer(),
                              FluxIconButton(
                                label: widget.dark
                                    ? l.appearance_modeLight
                                    : l.appearance_modeDark,
                                onPressed: widget.changeTheme,
                                icon: AppIcon(
                                  widget.dark
                                      ? AppIcons.lightMode
                                      : AppIcons.darkMode,
                                  size: 21,
                                ),
                              ),
                              FluxIconButton(
                                label: l.gallery_reset,
                                onPressed: _reset,
                                icon: AppIcon(AppIcons.reset, size: 21),
                              ),
                              if (!showTools)
                                FluxIconButton(
                                  label: l.gallery_preview,
                                  onPressed: () =>
                                      setState(() => _showInspector = true),
                                  icon: AppIcon(AppIcons.tune, size: 21),
                                ),
                            ],
                          ),
                        ),
                        if (!showNav)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                            child: devices,
                          ),
                        const FluxDivider(height: 1),
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (showNav) ...[
                                SizedBox(width: 190, child: nav),
                                const FluxDivider.vertical(width: 1),
                              ],
                              Expanded(
                                key: const ValueKey('canvas'),
                                child: ColoredBox(
                                  color: scheme.surfaceContainerLow,
                                  child: _stage(context, l),
                                ),
                              ),
                              if (showTools) ...[
                                const FluxDivider.vertical(width: 1),
                                SizedBox(width: 264, child: tools),
                              ],
                            ],
                          ),
                        ),
                        const FluxDivider(height: 1),
                        const GalleryPerformance(),
                      ],
                    ),
                  ),
                ),
                if (panel != null) ...[
                  ModalBarrier(
                    color: scheme.scrim.withValues(alpha: .30),
                    onDismiss: close,
                    semanticsLabel: ControlLocalizations.of(context)
                        .modalBarrierDismissLabel,
                  ),
                  Align(
                    alignment: _showInspector!
                        ? AlignmentDirectional.centerEnd
                        : AlignmentDirectional.centerStart,
                    child: FocusScope(
                      autofocus: true,
                      child: SizedBox(
                        width: math.min(320, bounds.maxWidth * .86),
                        height: double.infinity,
                        child: FluxSurface(
                          color: scheme.surface,
                          child: SafeArea(child: panel),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _stage(BuildContext context, Translations l) => LayoutBuilder(
    builder: (context, bounds) {
      final narrow = bounds.maxWidth < 680;
      final header = narrow ? 100.0 : 56.0;
      if (bounds.maxWidth <= 0 || bounds.maxHeight <= header) {
        return const SizedBox.shrink();
      }
      final area = Size(bounds.maxWidth, bounds.maxHeight - header);
      final preset = _viewport.size;
      final size = preset == null ? area : (_rotated ? preset.flipped : preset);
      final scale = math.min(
        area.width / size.width,
        area.height / size.height,
      );
      final zoom = _fit ? math.min(1.0, scale) : 1.0;
      final platform = _platform ?? _viewport.platform ?? defaultTargetPlatform;
      final input = _input ?? FluxInput.forPlatform(platform);
      final density = _density ?? input.defaultDensity;
      final theme = FluxTheme.of(context);
      final media = MediaQuery.of(context);
      final options = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: _OverrideMenu<TargetPlatform>(
              tooltip: l.gallery_platform,
              value: _platform,
              effective: platform,
              options: _platformLabels,
              onChanged: (v) => setState(() => _platform = v),
            ),
          ),
          Flexible(
            child: _OverrideMenu<FluxInput>(
              tooltip: l.gallery_input,
              value: _input,
              effective: input,
              options: _inputLabels(l),
              onChanged: (v) => setState(() => _input = v),
            ),
          ),
        ],
      );

      // 在完整的逻辑视口内布局。缩放只影响绘制和命中测试，不改弹层坐标。
      final preview = SizedBox.fromSize(
        size: size,
        child: GalleryPreviewScope(
          key: ValueKey(_generation),
          child: MediaQuery(
            data: media.copyWith(
              size: size,
              textScaler: TextScaler.linear(_fontScale),
              reduceMotion: _reduced || media.reduceMotion,
              disableAnimations: _reduced || media.disableAnimations,
            ),
            child: FluxAdaptiveScope(
              platform: platform,
              input: input,
              child: FluxTheme(
                data: FluxTheme.of(context).copyWith(
                  platform: platform,
                  extensions: [
                    UiShapes(
                      scale: _corners.shapes.scale,
                      max: _corners.shapes.max,
                    ),
                  ],
                ),
                child: FluxTheme(
                  data: theme.copyWith(
                    shapes: _corners.shapes,
                    density: density,
                  ),
                  child: _PreviewNavigator(
                    child: _Examples(
                      sample: _sample,
                      mode: _mode,
                      open: _select,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return Column(
        children: [
          SizedBox(
            height: header,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: narrow ? 10 : 16),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _sample.label(l),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.title.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (!narrow)
                        Expanded(
                          flex: 2,
                          child: Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: options,
                          ),
                        ),
                      const SizedBox(width: 8),
                      Text(
                        '${size.width.round()} × ${size.height.round()} dp',
                        style: theme.text.label.copyWith(
                          color: theme.colors.secondary,
                        ),
                      ),
                      if (preset != null)
                        FluxIconButton(
                          label: l.gallery_rotate,
                          icon: AppIcon(AppIcons.rotateScreen, size: 18),
                          onPressed: () => setState(() => _rotated = !_rotated),
                        ),
                      if (scale < 1)
                        FluxButton(
                          variant: FluxButtonVariant.plain,
                          onPressed: () => setState(() => _fit = !_fit),
                          child: FluxTooltip(
                            message: _fit
                                ? l.gallery_actualSize
                                : l.gallery_fitWidth,
                            child: Text('${(zoom * 100).round()}%'),
                          ),
                        ),
                    ],
                  ),
                  if (narrow) options,
                ],
              ),
            ),
          ),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                primary: false,
                scrollDirection: Axis.horizontal,
                child: SingleChildScrollView(
                  primary: false,
                  child: SizedBox.fromSize(
                    size: size * zoom,
                    child: FittedBox(child: preview),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}
