import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';

import '../../l10n/s.dart';
import '../../theme/accent_colors.dart';
import '../../theme/app_theme.dart' show AppThemeBridge;

/// 子引擎先绘制首帧，再读取偏好及连接宿主。初始化异常也有关闭和重试入口。
class MiniAppWindowStartup extends StatefulWidget {
  const MiniAppWindowStartup({
    super.key,
    required this.initialize,
    required this.onClose,
  });
  final Future<Widget> Function() initialize;
  final VoidCallback onClose;

  @override
  State<MiniAppWindowStartup> createState() => _MiniAppWindowStartupState();
}

class _MiniAppWindowStartupState extends State<MiniAppWindowStartup> {
  Widget? _application;
  Object? _error;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final attempt = ++_attempt;
    setState(() {
      _error = null;
    });
    try {
      final application = await widget.initialize();
      if (mounted && attempt == _attempt) {
        setState(() => _application = application);
      }
    } catch (error) {
      if (mounted && attempt == _attempt) {
        setState(() {
          _error = error;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_application != null) return _application!;
    return TranslationProvider(
      child: Builder(
        builder: (context) => AppWindow(
          builder: (context, child) => AppThemeBridge(child: child!),
          // 启动页使用自己的 Navigator，不能把加载路由迁入完整 MainApp。
          locale: TranslationProvider.of(context).flutterLocale,
          supportedLocales: AppLocaleUtils.supportedLocales,
          theme: FluxThemeData.standard(colorScheme: buildSeedPalette(seedColor: AccentColors.defaultSeed)),
          darkTheme: FluxThemeData.standard(
            colorScheme: buildSeedPalette(seedColor: AccentColors.defaultSeed, brightness: Brightness.dark),
          ),
          home: PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) widget.onClose();
            },
            child: FluxScaffold(
              appBar: FluxPageBar(
                leading: AppCloseButton(onPressed: widget.onClose),
                title: const Text('FluxDO'),
              ),
              body: _error != null
                  ? FluxEmptyState(
                      icon: AppIcon(AppIcons.error),
                      title: context.l10n.miniApp_launchFailed,
                      message: _error is TimeoutException
                          ? context.l10n.error_requestTimeoutRetry
                          : context.l10n.miniApp_metadataFailed,
                      action: FluxButton(
                        onPressed: _load,
                        icon: AppIcon(AppIcons.reload),
                        child: Text(context.l10n.miniApp_retry),
                      ),
                    )
                  : Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const FluxSpinner(),
                          const SizedBox(height: 20),
                          Text(context.l10n.miniApp_launchPreparing),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
