import 'dart:ffi';
import 'dart:io';

import 'generated/ffi_preflight.g.dart';
import 'generated/fluxdo_ffi.g.dart';

export 'generated/ffi_preflight.g.dart' show FluxdoModule;

typedef FluxdoCoreImage = ({FluxdoFfi bindings, String? path});

/// 统一原生核心（`libfluxdo_core`）的五端动态/静态库加载器。
///
/// 不依赖网络日志或业务单例，可在主 Isolate 与后台 Worker Isolate 中安全调用。
abstract final class FluxdoCoreLibrary {
  static const String _androidLib = 'libfluxdo_core.so';
  static const String _macOsLib = 'libfluxdo_core.dylib';
  static const String _windowsLib = 'fluxdo_core.dll';
  static const String _linuxLib = 'libfluxdo_core.so';

  /// 首次调用前解析当前模块的全部发布入口，业务层直接复用绑定中缓存的指针。
  static FluxdoFfi? open(
    FluxdoModule module, {
    void Function(String message)? onLog,
    void Function(String error)? onError,
  }) => resolve(module, onLog: onLog, onError: onError)?.bindings;

  /// FRB 复用 C 绑定选定的映像。path 为 null 时只能使用进程映像。
  static FluxdoCoreImage? resolve(
    FluxdoModule module, {
    void Function(String message)? onLog,
    void Function(String error)? onError,
  }) {
    try {
      if (Platform.isIOS) {
        return _checked(module, DynamicLibrary.process(), null);
      }
      if (Platform.isAndroid) {
        return _checked(module, DynamicLibrary.open(_androidLib), _androidLib);
      }
      final isTest = Platform.environment['FLUTTER_TEST'] == 'true';
      // 桌面测试指定的产物优先于进程和其他路径，防止实际校验了旧副本。
      final override = isTest ? Platform.environment['FLUXDO_TEST_CORE'] : null;
      if (override != null && override.isNotEmpty) {
        final path = File(override).absolute.path;
        return _checked(module, DynamicLibrary.open(path), path);
      }
      if (Platform.isMacOS) {
        try {
          final image = _checked(module, DynamicLibrary.process(), null);
          onLog?.call('[Core] 复用 macOS 原生宿主持有的原生核心');
          return image;
        } on ArgumentError catch (error) {
          // 网络必须复用 NetCoreLibraryHost 持有的映像，避免热重启后出现两份运行时。
          if (module == FluxdoModule.net && !isTest) {
            throw StateError('macOS 原生宿主未加载完整的网络核心，请完整停止并重新运行应用。$error');
          }
        }
        return _loadBundled(
          module,
          _macOsLib,
          bundleDirs: const ['../Frameworks', '../Resources/native'],
          sourceDirs: const ['macos/Runner/native'],
          onLog: onLog,
        );
      }
      if (Platform.isWindows || Platform.isLinux) {
        return _loadBundled(
          module,
          Platform.isWindows ? _windowsLib : _linuxLib,
          bundleDirs: const ['native'],
          sourceDirs: ['${Platform.operatingSystem}/runner/native'],
          onLog: onLog,
        );
      }
    } catch (error) {
      onError?.call('加载原生核心 ${module.name} 失败: $error');
    }
    return null;
  }

  static FluxdoCoreImage _checked(
    FluxdoModule module,
    DynamicLibrary library,
    String? path,
  ) {
    final bindings = FluxdoFfi(library);
    module.preflight(bindings, platform: Platform.operatingSystem);
    return (bindings: bindings, path: path);
  }

  static FluxdoCoreImage _loadBundled(
    FluxdoModule module,
    String libName, {
    required List<String> bundleDirs,
    required List<String> sourceDirs,
    void Function(String message)? onLog,
  }) {
    final execDir = File(Platform.resolvedExecutable).parent.path;
    final roots = <String>[
      ?_projectRootFromBuildPath(Platform.resolvedExecutable),
      Directory.current.path,
    ];
    final isTest = Platform.environment['FLUTTER_TEST'] == 'true';
    final candidates = <String>[
      // 测试环境优先命中 workspace 刚编译的 target 产物，避免加载旧版 staged 副本。
      if (isTest)
        for (final root in roots) ...[
          '$root/core/target/release/$libName',
          '$root/core/target/debug/$libName',
        ],
      for (final dir in bundleDirs) '$execDir/$dir/$libName',
      for (final root in roots) ...[
        for (final dir in sourceDirs) '$root/$dir/$libName',
        '$root/core/target/release/$libName',
        '$root/core/target/debug/$libName',
      ],
    ];

    final seen = <String>{};
    for (final path in candidates) {
      if (!seen.add(path)) continue;
      if (!File(path).existsSync()) continue;
      final DynamicLibrary library;
      try {
        library = DynamicLibrary.open(path);
      } on ArgumentError {
        continue;
      }
      // 映像一经加载就校验完整性，缺少入口时不能再切换到另一份运行时。
      final image = _checked(module, library, path);
      onLog?.call('[Core] 加载原生核心: $path');
      return image;
    }
    return _checked(module, DynamicLibrary.open(libName), libName);
  }

  static String? _projectRootFromBuildPath(String execPath) {
    final normalized = execPath.replaceAll('\\', '/');
    final buildIndex = normalized.indexOf('/build/');
    return buildIndex > 0 ? normalized.substring(0, buildIndex) : null;
  }
}
