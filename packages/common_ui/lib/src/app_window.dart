import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'app_navigation_actions.dart';
import 'app_refresh_progress.dart';
import 'control_localizations.dart';
import 'predictive_back_cupertino_transitions.dart';
import 'route_interaction.dart';

Widget _controlGlyph(FluxGlyphKind kind) => AppIcon(switch (kind) {
  FluxGlyphKind.back => AppIcons.back,
  FluxGlyphKind.close => AppIcons.close,
  FluxGlyphKind.check => AppIcons.check,
  FluxGlyphKind.chevronDown => AppIcons.chevronDown,
  FluxGlyphKind.unfold => AppIcons.unfold,
  FluxGlyphKind.chevronLeft => AppIcons.chevronLeft,
  FluxGlyphKind.chevronRight => AppIcons.chevronRight,
  FluxGlyphKind.more => AppIcons.moreVert,
});

Widget _popupTransition(
  ModalRoute<dynamic> route,
  Alignment alignment,
  Widget child,
) => wrapPredictiveBackForModalRoute(
  route: route,
  style: PredictiveBackModalStyle.dialog,
  alignment: alignment,
  child: child,
);

/// 一个窗口只安装一套导航、输入追踪和提示队列。主题位于导航器之上，
/// 因此独立页面、浮层和导航器外的窗口装饰都能读到同一帧的值。
class AppWindow extends StatefulWidget {
  const AppWindow({
    super.key,
    this.home,
    this.routes = const {},
    this.initialRoute,
    this.navigatorKey,
    this.navigatorObservers = const [],
    this.builder,
    this.title = '',
    this.theme,
    this.darkTheme,
    this.themeMode = FluxThemeMode.system,
    this.themeAnimationDuration = const Duration(milliseconds: 200),
    this.locale,
    this.supportedLocales = const [Locale('en', 'US')],
    this.scrollBehavior = const FluxScrollBehavior(),
    this.debugShowCheckedModeBanner = true,
  });

  final Widget? home;
  final Map<String, WidgetBuilder> routes;
  final String? initialRoute;
  final GlobalKey<NavigatorState>? navigatorKey;
  final List<NavigatorObserver> navigatorObservers;
  final TransitionBuilder? builder;
  final String title;
  final FluxThemeData? theme;
  final FluxThemeData? darkTheme;
  final FluxThemeMode themeMode;
  final Duration themeAnimationDuration;
  final Locale? locale;
  final Iterable<Locale> supportedLocales;
  final ScrollBehavior scrollBehavior;
  final bool debugShowCheckedModeBanner;

  @override
  State<AppWindow> createState() => _AppWindowState();
}

class _AppWindowState extends State<AppWindow> {
  final _heroes = HeroController();

  @override
  void dispose() {
    _heroes.dispose();
    super.dispose();
  }

  static PageRoute<T> _route<T>(
    RouteSettings settings,
    WidgetBuilder builder,
  ) => InteractionPageRoute<T>(settings: settings, builder: builder);

  @override
  Widget build(BuildContext context) => HeroControllerScope(
    controller: _heroes,
    child: WidgetsApp(
      navigatorKey: widget.navigatorKey,
      navigatorObservers: widget.navigatorObservers,
      pageRouteBuilder: _route,
      routes: widget.routes,
      initialRoute: widget.initialRoute,
      title: widget.title,
      color: widget.theme?.colorScheme.primary ?? FluxPalette.light.primary,
      locale: widget.locale,
      localizationsDelegates: ControlLocalizations.delegates,
      supportedLocales: widget.supportedLocales,
      debugShowCheckedModeBanner: widget.debugShowCheckedModeBanner,
      builder: _window,
      home: widget.home,
    ),
  );

  static Widget _leading(BuildContext context, bool close) =>
      close ? const AppCloseButton() : const AppBackButton();

  Widget _window(BuildContext context, Widget? navigator) {
    final dark = switch (widget.themeMode) {
      FluxThemeMode.system =>
        MediaQuery.platformBrightnessOf(context) == Brightness.dark,
      FluxThemeMode.light => false,
      FluxThemeMode.dark => true,
    };
    final supplied =
        (dark ? widget.darkTheme : null) ??
        widget.theme ??
        FluxTheme.of(context);
    final bar = supplied.appBarTheme;
    final data = bar.leadingBuilder == null
        ? supplied.copyWith(
            extensions: [
              ...supplied.extensions.values,
              bar.copyWith(leadingBuilder: _leading),
            ],
          )
        : supplied;
    final labels = ControlLocalizations.of(context);
    final builder = widget.builder;
    final content = builder == null
        ? navigator ?? const SizedBox.shrink()
        : Builder(builder: (context) => builder(context, navigator));
    final duration = isReducedMotionEnabled(context)
        ? Duration.zero
        : widget.themeAnimationDuration;
    return FluxInputTracker(
      platform: data.platform,
      child: FluxControlLabels(
        back: labels.backButtonTooltip,
        close: labels.closeButtonTooltip,
        delete: labels.deleteButtonTooltip,
        dismiss: labels.modalBarrierDismissLabel,
        menu: labels.popupMenuLabel,
        showMenu: labels.showMenuTooltip,
        dismissMenu: labels.menuDismissLabel,
        child: TweenAnimationBuilder<FluxThemeData>(
          duration: duration,
          tween: _WindowThemeTween(data),
          builder: (context, value, child) {
            final input = FluxAdaptiveScope.maybeOf(context)?.input;
            // 触屏桌面在第一次触摸后提升默认命中范围。局部主题仍可独立覆盖。
            final effective =
                value.density == FluxDensity.compact &&
                    value.platform.isDesktopPlatform &&
                    input?.defaultDensity == FluxDensity.touch
                ? value.copyWith(density: FluxDensity.touch)
                : value;
            final accent = effective.colorScheme.primary;
            return FluxTheme(
              data: effective,
              child: IconTheme(
                data: effective.iconTheme,
                child: DefaultTextStyle(
                  style: effective.text.body,
                  child: DefaultSelectionStyle(
                    cursorColor: accent,
                    selectionColor: accent.withValues(alpha: .22),
                    child: child!,
                  ),
                ),
              ),
            );
          },
          child: ScrollConfiguration(
            behavior: widget.scrollBehavior,
            child: FluxPopupTransitions(
              builder: _popupTransition,
              child: FluxGlyphTheme(
                builder: _controlGlyph,
                child: FluxRefreshTheme(
                  builder: AppRefreshProgress.buildIndicator,
                  child: FluxMessenger(child: content),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WindowThemeTween extends Tween<FluxThemeData> {
  _WindowThemeTween(FluxThemeData data) : super(end: data);

  @override
  FluxThemeData lerp(double t) => FluxThemeData.lerp(begin!, end!, t);
}
