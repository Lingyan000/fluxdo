import 'dart:ffi';
import 'dart:io';

/// 统一原生核心（`libfluxdo_core`）的五端动态/静态库加载器。
///
/// 不依赖网络日志或业务单例，可在主 Isolate 与后台 Worker Isolate 中安全调用。
abstract final class FluxdoCoreLibrary {
  static const String _androidLib = 'libfluxdo_core.so';
  static const String _macOsLib = 'libfluxdo_core.dylib';
  static const String _windowsLib = 'fluxdo_core.dll';
  static const String _linuxLib = 'libfluxdo_core.so';

  /// 加载 `libfluxdo_core` 并校验 [requiredSymbol] 存在。
  ///
  /// [strictMacOsHost] 为 true 时（网络核心路径），macOS 应用运行期强制复用
  /// `NetCoreLibraryHost` 在进程内持有的映像，禁止按路径二次 `dlopen` 避免热重启
  /// 加载出两份静态运行时状态；测试环境（`FLUTTER_TEST=true`）仍允许按路径加载。
  static DynamicLibrary? open({
    required String requiredSymbol,
    bool strictMacOsHost = false,
    void Function(String message)? onLog,
    void Function(String error)? onError,
  }) {
    try {
      if (Platform.isIOS) {
        final process = DynamicLibrary.process();
        if (process.providesSymbol(requiredSymbol)) {
          return process;
        }
        onError?.call('iOS 静态链接核心缺少符号: $requiredSymbol');
        return null;
      }
      if (Platform.isAndroid) {
        final lib = DynamicLibrary.open(_androidLib);
        if (lib.providesSymbol(requiredSymbol)) {
          return lib;
        }
        onError?.call('Android 原生核心缺少符号: $requiredSymbol');
        return null;
      }
      if (Platform.isMacOS) {
        final process = DynamicLibrary.process();
        if (process.providesSymbol(requiredSymbol)) {
          onLog?.call('[Core] 复用 macOS 原生宿主持有的原生核心');
          return process;
        }
        final isTest = Platform.environment['FLUTTER_TEST'] == 'true';
        if (strictMacOsHost && !isTest) {
          onError?.call('macOS 原生宿主未加载原生核心，请完整停止并重新运行应用');
          return null;
        }
        return _loadBundled(
          _macOsLib,
          requiredSymbol: requiredSymbol,
          bundleDirs: const ['../Frameworks', '../Resources/native'],
          sourceDirs: const ['macos/Runner/native'],
          onLog: onLog,
        );
      }
      if (Platform.isWindows) {
        return _loadBundled(
          _windowsLib,
          requiredSymbol: requiredSymbol,
          bundleDirs: const ['native'],
          sourceDirs: const ['windows/runner/native'],
          onLog: onLog,
        );
      }
      if (Platform.isLinux) {
        return _loadBundled(
          _linuxLib,
          requiredSymbol: requiredSymbol,
          // linux/CMakeLists.txt 把 runner/native/ 装到 bundle 的 native/ 下
          bundleDirs: const ['native'],
          sourceDirs: const ['linux/runner/native'],
          onLog: onLog,
        );
      }
    } catch (e) {
      onError?.call('加载原生核心失败: $e');
    }
    return null;
  }

  static DynamicLibrary? _loadBundled(
    String libName, {
    required String requiredSymbol,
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
      try {
        final lib = DynamicLibrary.open(path);
        if (lib.providesSymbol(requiredSymbol)) {
          onLog?.call('[Core] 加载原生核心: $path');
          return lib;
        }
      } catch (_) {
        continue;
      }
    }

    try {
      final lib = DynamicLibrary.open(libName);
      if (lib.providesSymbol(requiredSymbol)) {
        return lib;
      }
    } catch (_) {}
    return null;
  }

  static String? _projectRootFromBuildPath(String execPath) {
    final normalized = execPath.replaceAll('\\', '/');
    final buildIndex = normalized.indexOf('/build/');
    return buildIndex > 0 ? normalized.substring(0, buildIndex) : null;
  }
}
