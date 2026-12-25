part of '../fluxdo_webview.dart';

class WebView extends StatelessWidget {
  const WebView({super.key, required this.config});
  final WebViewConfig config;

  /// 网页画面是否由 Flutter 纹理承载，可直接参与合成和取色。
  static bool get usesTexture =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;

  @override
  Widget build(BuildContext context) => WebViewPlatform.instance.build(config);
}

const _viewType = 'fluxdo/webview';
const _codec = StandardMessageCodec();

class _Mount extends StatefulWidget {
  _Mount(this.config) : super(key: ObjectKey(config.keepAlive));
  final WebViewConfig config;
  @override
  State<_Mount> createState() => _MountState();
}

class _MountState extends State<_Mount> {
  late final _Page page;
  bool ready = false;
  bool get current =>
      mounted && identical(page.owner, this) && page.session.acceptsEvents;

  @override
  void initState() {
    super.initState();
    final config = widget.config;
    page = config.keepAlive?._obtain(config) ?? _Page(config, headless: false);
    if (page.owner != null) page.detach(page.owner!);
    page.owner = this;
    page.controller._bind(config);
    unawaited(_start().catchError(_failed));
  }

  Future<void> _start() async {
    await page.session.start();
    if (!current) return;
    setState(() => ready = true);
    if (WebView.usesTexture) await page.activate();
  }

  void _created(int id) {
    if (current) unawaited(page.activate(id).catchError(_failed));
  }

  // 平台视图在创建回调里提交首次导航，失败时也要撤销已创建的保活页。
  Future<void> _failed(Object error, StackTrace stack) async {
    await page.session.close().catchError(_report);
    if (!mounted) return;
    if (ready) setState(() => ready = false);
    _report(error, stack);
  }

  @override
  void didUpdateWidget(covariant _Mount oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (current) page.controller._bind(widget.config);
  }

  @override
  void dispose() {
    page.detach(this);
    if (widget.config.keepAlive == null) {
      unawaited(page.session.close().catchError(_report));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!ready || !current) return const SizedBox.expand();
    final id = page.controller._id;
    final gestures = widget.config.gestureRecognizers;
    if (WebView.usesTexture) {
      return _DesktopView(controller: page.controller, texture: page.texture!);
    }
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS => UiKitView(
        viewType: _viewType,
        creationParams: id,
        creationParamsCodec: _codec,
        gestureRecognizers: gestures,
        onPlatformViewCreated: _created,
      ),
      TargetPlatform.macOS => AppKitView(
        viewType: _viewType,
        creationParams: id,
        creationParamsCodec: _codec,
        gestureRecognizers: gestures,
        onPlatformViewCreated: _created,
      ),
      TargetPlatform.android => PlatformViewLink(
        viewType: _viewType,
        surfaceFactory: (context, controller) => AndroidViewSurface(
          controller: controller as AndroidViewController,
          gestureRecognizers:
              gestures ?? const <Factory<OneSequenceGestureRecognizer>>{},
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        ),
        onCreatePlatformView: (params) =>
            PlatformViewsService.initExpensiveAndroidView(
                id: params.id,
                viewType: _viewType,
                layoutDirection: Directionality.of(context),
                creationParams: id,
                creationParamsCodec: _codec,
                onFocus: () => params.onFocusChanged(true),
              )
              ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
              ..addOnPlatformViewCreatedListener(_created)
              ..create(),
      ),
      _ => throw UnsupportedError('当前平台没有可用的网页视图'),
    };
  }
}

void _report(Object error, StackTrace stack) {
  FlutterError.reportError(
    FlutterErrorDetails(
      exception: error,
      stack: stack,
      library: 'fluxdo_webview',
    ),
  );
}
