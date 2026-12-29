import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:window_manager/legacy.dart';

import 'gallery.dart';

/// 用独立入口运行，预览不连接论坛或读写用户偏好。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await LocaleSettings.useDeviceLocale();
  runApp(TranslationProvider(child: const FluxGallery()));
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    // 与应用入口共用能找到隐藏窗口的适配，冷启动时 Windows 还没有活动窗口。
    // ignore: deprecated_member_use
    final manager = windowManager;
    await manager.ensureInitialized();
    await manager.waitUntilReadyToShow(null, () async {
      await manager.setTitle('Flux UI Gallery');
      await manager.show();
      await manager.focus();
    });
  }
}
