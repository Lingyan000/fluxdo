import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/s.dart';
import '../../../services/storage/secret_store.dart';
import '../../../services/toast_service.dart';
import 'metaverse_plugin_file_queue.dart';
import 'metaverse_plugin_file_reader.dart';
import 'metaverse_plugin_installer.dart';
import 'providers/metaverse_plugin_providers.dart';
import 'ui/metaverse_plugin_dialogs.dart';

/// 系统文件入口复用插件安装器和权限确认界面。
class MetaversePluginFileService {
  MetaversePluginFileService._();
  static final instance = MetaversePluginFileService._();
  static const _channel = MethodChannel('com.fluxdo/plugin_files');
  late final _queue = MetaversePluginFileQueue(
    onEntryConsumed: (entry) => unawaited(_releaseFile(entry)),
    onError: (error, _) {
      ToastService.showError(
        error is SecretStoreException
            ? S.current.metaverse_secretStorageUnavailable
            : S.current.metaverse_pluginInstallFailed(error.toString()),
      );
    },
  );
  BuildContext? _context;
  bool _started = false;

  static Future<void> _releaseFile(MetaversePluginFileEntry entry) async {
    if (!Platform.isIOS && !Platform.isMacOS) return;
    await releaseFileForPlatform(entry);
  }

  /// 向 Apple 原生通道发送文件授权释放参数（有 token 优先传结构化负载，兼容旧 URI 字符串）。
  @visibleForTesting
  static Future<void> releaseFileForPlatform(
    MetaversePluginFileEntry entry,
  ) async {
    final Object arguments = entry.token != null && entry.token!.isNotEmpty
        ? <String, String>{'uri': entry.uri.toString(), 'token': entry.token!}
        : entry.uri.toString();
    try {
      await _channel.invokeMethod<void>('releaseFile', arguments);
    } on PlatformException catch (error) {
      debugPrint('[PluginFiles] ${error.code}');
    } on MissingPluginException {
      // 旧 runner 热重启时没有文件授权通道。
    }
  }

  /// 解析原生 `takePendingFiles` 的单项（兼容新 `{uri, token}` 结构与旧路径/URI 字符串）。
  @visibleForTesting
  static MetaversePluginFileEntry? parseNativePendingItem(
    Object? raw, {
    required bool windows,
  }) {
    if (raw is String) {
      final uri = fileArgument(raw, windows: windows);
      return uri == null ? null : MetaversePluginFileEntry(uri: uri);
    }
    if (raw is Map) {
      final rawUri = raw['uri'];
      if (rawUri is! String) return null;
      final uri = fileArgument(rawUri, windows: windows);
      if (uri == null) return null;
      final rawToken = raw['token'];
      final token = rawToken is String && rawToken.isNotEmpty ? rawToken : null;
      return MetaversePluginFileEntry(uri: uri, token: token);
    }
    return null;
  }

  void initialize(List<String> arguments) {
    if (_started) return;
    _started = true;
    for (final argument in arguments) {
      final uri = fileArgument(argument, windows: Platform.isWindows);
      if (uri != null) _queue.add(uri);
    }
    if (Platform.isWindows ||
        Platform.isLinux ||
        Platform.isIOS ||
        Platform.isMacOS) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'filesAvailable') await _takeNativeFiles();
      });
      unawaited(_takeNativeFiles());
    }
  }

  Future<void> _takeNativeFiles() async {
    try {
      final items = await _channel.invokeListMethod<dynamic>(
        'takePendingFiles',
      );
      for (final item in items ?? const <dynamic>[]) {
        final entry = parseNativePendingItem(
          item,
          windows: Platform.isWindows,
        );
        if (entry != null) _queue.addEntry(entry);
      }
    } on MissingPluginException {
      // 热重启可能仍使用尚未包含文件入口的旧 runner。
    } on PlatformException catch (error) {
      debugPrint('[PluginFiles] ${error.code}');
    }
  }

  static Uri? fileArgument(String value, {required bool windows}) {
    final isFileUri = value.toLowerCase().startsWith('file:');
    if (!isFileUri && !value.toLowerCase().endsWith('.fluxplugin')) return null;
    final Uri? uri;
    try {
      uri = isFileUri ? Uri.tryParse(value) : Uri.file(value, windows: windows);
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
    if (uri == null ||
        uri.scheme != 'file' ||
        uri.hasQuery ||
        uri.hasFragment ||
        !uri.path.toLowerCase().endsWith('.fluxplugin')) {
      return null;
    }
    return uri;
  }

  bool handleUri(Uri uri) {
    // Android 文档提供器常用不带文件名的 content URI，平台层核对显示名称。
    if (Platform.isAndroid && uri.scheme == 'content') {
      _queue.add(uri);
      return true;
    }
    if (uri.scheme != 'file' ||
        uri.hasQuery ||
        uri.hasFragment ||
        !uri.path.toLowerCase().endsWith('.fluxplugin')) {
      return false;
    }
    // Apple 原生入口保留带授权的 URL，并通过平台队列交付全部文件。
    if (Platform.isIOS || Platform.isMacOS) return true;
    _queue.add(uri);
    return true;
  }

  void attach(BuildContext context) {
    _context = context;
    _queue.attachEntries((entry) => _install(context, entry));
  }

  void detach(BuildContext context) {
    if (!identical(_context, context)) return;
    _context = null;
    _queue.detach();
  }

  Future<bool> _install(
    BuildContext context,
    MetaversePluginFileEntry entry,
  ) async {
    if (!context.mounted) return false;
    final container = ProviderScope.containerOf(context, listen: false);
    final installer = MetaversePluginInstaller(
      network: container.read(metaversePluginNetworkProvider),
      reservedHosts: container.read(metaversePluginStoreProvider).reservedHosts,
    );
    final package = await installer.importBundle(
      MetaversePluginFileReader.read(entry.uri, token: entry.token),
    );
    if (!context.mounted) return false;
    final controller = container.read(metaversePluginsProvider.notifier);
    final choices = await showMetaversePluginInstallSheet(
      context,
      package.manifest,
      package: package,
      previous: controller.byId(package.manifest.id),
      isUpdate: controller.byId(package.manifest.id) != null,
      initialBlocked: controller.reviewPermissions(package),
    );
    if (choices == null) return true;
    await controller.install(package, choices: choices);
    ToastService.showSuccess(
      S.current.metaverse_pluginInstalled(
        package.manifest.localizedName(S.current.localeName),
      ),
    );
    return true;
  }
}
