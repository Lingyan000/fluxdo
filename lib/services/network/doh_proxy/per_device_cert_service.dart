import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/net_core_service.dart';

/// Per-device CA 证书管理服务
///
/// 每台设备生成唯一的 CA 证书，避免所有用户共享同一私钥。
/// 全平台可用：iOS 强制启用，其他平台通过 CertPreferenceService 可选启用。
/// installProfile() / _buildMobileConfig() 仅 iOS 调用。
class PerDeviceCertService {
  PerDeviceCertService._();
  static final PerDeviceCertService instance = PerDeviceCertService._();

  @visibleForTesting
  PerDeviceCertService.forTesting({
    required Future<Directory> Function() certsDirectory,
    ({String certPem, String keyPem})? Function()? generateCa,
    Future<({String certPem, String keyPem})?> Function()? generateCaAsync,
    ({
      bool Function(SendPort port, String name) register,
      SendPort? Function(String name) lookup,
      bool Function(String name) remove,
    })?
    isolateNameServer,
  }) : assert(
         generateCa != null || generateCaAsync != null,
         '测试必须提供 generateCa 或 generateCaAsync 之一',
       ),
       _directoryProvider = certsDirectory,
       _generator = generateCa,
       _asyncGenerator = generateCaAsync,
       _isolateNameServerOverride = isolateNameServer;

  Future<Directory> Function()? _directoryProvider;
  ({String certPem, String keyPem})? Function()? _generator;
  Future<({String certPem, String keyPem})?> Function()? _asyncGenerator;
  ({
    bool Function(SendPort port, String name) register,
    SendPort? Function(String name) lookup,
    bool Function(String name) remove,
  })?
  _isolateNameServerOverride;
  Future<void> _operations = Future<void>.value();
  static final Random _random = Random.secure();
  static final Map<String, Future<void>> _inIsolateQueues =
      <String, Future<void>>{};
  static const String _isolateLockPrefix = 'fluxdo.per_device_cert_lock.';
  static const String _isolateProbePrefix = 'fluxdo.per_device_cert_probe.';
  static const Duration _crossIsolateLockTimeout = Duration(seconds: 30);
  static int _probeSeq = 0;

  String _randomHex(int byteCount) => List<int>.generate(
    byteCount,
    (_) => _random.nextInt(256),
  ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  String _uniqueTempPath(String bundlePath) {
    final micros = DateTime.now().microsecondsSinceEpoch;
    return '$bundlePath.$pid.$micros.${_randomHex(8)}.tmp';
  }

  /// 将目录路径规范化为跨实例 / 跨 isolate 一致的互斥键（解符号链接、统一分隔符、Windows 忽略大小写）。
  static Future<String> _canonicalDirectoryKey(Directory dir) async {
    String resolved;
    try {
      resolved = await dir.resolveSymbolicLinks();
    } catch (_) {
      resolved = dir.absolute.path;
    }
    var normalized = resolved.replaceAll('\\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      if (Platform.isWindows &&
          normalized.length == 3 &&
          normalized[1] == ':') {
        break;
      }
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  /// 层 1（同 isolate 内多实例串行）：按规范化目录路径维护自清理 FIFO 队列，
  /// 严格串行同 isolate 下的所有 [PerDeviceCertService] 实例操作。
  static Future<T> _withInIsolateQueue<T>(
    String canonicalDir,
    Future<T> Function() action,
  ) {
    final previous = _inIsolateQueues[canonicalDir] ?? Future<void>.value();
    final completer = Completer<void>();
    final tail = completer.future;
    _inIsolateQueues[canonicalDir] = tail;

    Future<T> run() async {
      try {
        await previous;
        return await action();
      } finally {
        if (identical(_inIsolateQueues[canonicalDir], tail)) {
          _inIsolateQueues.remove(canonicalDir);
        }
        completer.complete();
      }
    }

    return run();
  }

  bool _registerIsolatePort(SendPort port, String name) =>
      _isolateNameServerOverride?.register(port, name) ??
      IsolateNameServer.registerPortWithName(port, name);

  SendPort? _lookupIsolatePort(String name) {
    final override = _isolateNameServerOverride;
    if (override != null) return override.lookup(name);
    return IsolateNameServer.lookupPortByName(name);
  }

  bool _removeIsolatePort(String name) =>
      _isolateNameServerOverride?.remove(name) ??
      IsolateNameServer.removePortNameMapping(name);

  /// 层 2（同进程跨 isolate 原子互斥）：基于 [IsolateNameServer] 底层 `std::mutex` 原子 CAS，
  /// 永不超时强抢，仅当前成功注册者负责移除映射并关闭端口；无 UI 引擎或名称服务缺失时优雅跳过。
  /// 同时保证 POSIX 下同进程任意时刻至多仅 1 个 fd 持有内核文件锁，杜绝 `close(other_fd)` 误释放。
  Future<T> _withCrossIsolateLock<T>(
    String canonicalDir,
    Future<T> Function() action,
  ) async {
    final lockName = '$_isolateLockPrefix$canonicalDir';
    final port = ReceivePort();
    var registered = false;
    var unsupported = false;
    final stopwatch = Stopwatch()..start();
    try {
      while (!registered && !unsupported) {
        try {
          registered = _registerIsolatePort(port.sendPort, lockName);
          if (!registered && _lookupIsolatePort(lockName) == null) {
            // C++ IsolateNameServer 缺失与持有者刚释放均可能出现 register=false 且 lookup=null：
            // 以唯一探针名注册再移出当场区分，避免名称服务缺失时误等 30s 抛异常。
            final probeName =
                '$_isolateProbePrefix$pid.${DateTime.now().microsecondsSinceEpoch}.${++_probeSeq}.${_randomHex(4)}';
            if (_registerIsolatePort(port.sendPort, probeName)) {
              try {
                _removeIsolatePort(probeName);
              } catch (_) {}
            } else {
              unsupported = true;
              break;
            }
          }
        } on UnsupportedError {
          unsupported = true;
          break;
        } catch (e) {
          debugPrint('[PerDeviceCert] IsolateNameServer 不可用，跳过跨 isolate 锁: $e');
          unsupported = true;
          break;
        }
        if (!registered) {
          if (stopwatch.elapsed >= _crossIsolateLockTimeout) {
            throw FileSystemException('获取 CA 跨 isolate 互斥锁超时', canonicalDir);
          }
          await Future<void>.delayed(
            Duration(milliseconds: 5 + _random.nextInt(10)),
          );
        }
      }
      if (unsupported) {
        port.close();
      }
      return await action();
    } finally {
      if (registered) {
        try {
          _removeIsolatePort(lockName);
        } catch (_) {}
      }
      port.close();
    }
  }

  /// 层 3（跨进程内核级文件锁）：打开持久化锁文件 `ca.json.lock`（永不删除）并获取阻塞独占锁，
  /// 进程异常退出时由 OS 内核立即自动释放，彻底消除删除锁文件导致的 TOCTOU 与僵尸锁。
  Future<T> _withKernelFileLock<T>(
    Directory dir,
    Future<T> Function() action,
  ) async {
    final lockFile = File('${dir.path}/ca.json.lock');
    final raf = await lockFile.open(mode: FileMode.append);
    var locked = false;
    try {
      await raf.lock(FileLock.blockingExclusive);
      locked = true;
      return await action();
    } finally {
      if (locked) {
        try {
          await raf.unlock();
        } catch (_) {}
      }
      try {
        await raf.close();
      } catch (_) {}
    }
  }

  /// 目录级三层正交互斥锁（层 1 同 isolate FIFO → 层 2 跨 isolate 原子映射 → 层 3 内核级文件锁）。
  Future<T> _withDirectoryLock<T>(
    Directory dir,
    Future<T> Function() action,
  ) async {
    await dir.create(recursive: true);
    final canonicalDir = await _canonicalDirectoryKey(dir);
    return _withInIsolateQueue(
      canonicalDir,
      () => _withCrossIsolateLock(
        canonicalDir,
        () => _withKernelFileLock(dir, action),
      ),
    );
  }

  @visibleForTesting
  Future<T> withDirectoryLockForTesting<T>(
    Directory dir,
    Future<T> Function() action,
  ) => _withDirectoryLock(dir, action);

  @visibleForTesting
  static Future<String> isolateLockNameForTesting(Directory dir) async {
    await dir.create(recursive: true);
    return '$_isolateLockPrefix${await _canonicalDirectoryKey(dir)}';
  }

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final result = _operations.then((_) => operation());
    _operations = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static const _certInstalledKey = 'per_device_cert_installed';

  String? _certPem;
  String? _keyPem;
  String? _loadedBundleRaw;
  bool _loaded = false;

  void _publishLoaded({
    required String certPem,
    required String keyPem,
    required String raw,
  }) {
    _certPem = certPem;
    _keyPem = keyPem;
    _loadedBundleRaw = raw;
    _loaded = true;
  }

  void _invalidateMemoryCache() {
    _certPem = null;
    _keyPem = null;
    _loadedBundleRaw = null;
    _loaded = false;
  }

  Future<bool> _isMemoryCacheFresh(File bundle) async {
    final expectedRaw = _loadedBundleRaw;
    if (!isLoaded || expectedRaw == null) return false;
    try {
      if (!await bundle.exists()) return false;
      return await bundle.readAsString() == expectedRaw;
    } catch (_) {
      return false;
    }
  }

  /// 获取 CA 证书 PEM
  String? get certPem => _certPem;

  /// 获取 CA 私钥 PEM
  String? get keyPem => _keyPem;

  /// 证书是否已加载
  bool get isLoaded => _loaded && _certPem != null && _keyPem != null;

  /// 确保 CA 证书存在（有则读取，无则经后台控制 Isolate 异步生成并原子落盘）。
  ///
  /// 所有检查、异步生成、旧格式迁移、原子发布与 [reset] 统一归入同一串行队列，
  /// 保证设置页与证书安装入口并发调用时内存信任锚点与磁盘文件 100% 一致。
  Future<bool> ensureCaCert() => _serialized(_ensureCaCert);

  Future<({String certPem, String keyPem})?> _generateCaMaterial() {
    final asyncGen = _asyncGenerator;
    if (asyncGen != null) return asyncGen();
    final syncGen = _generator;
    if (syncGen != null) {
      return Future<({String certPem, String keyPem})?>.value(syncGen());
    }
    return NetCoreService.instance.generateCaAsync();
  }

  Future<({String certPem, String keyPem, String raw})?> _readBundle(
    File bundle,
  ) async {
    try {
      final raw = await bundle.readAsString();
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (data['version'] != 1) return null;
      final cert = data['certPem'] as String;
      final key = data['keyPem'] as String;
      if (cert.trim().isEmpty || key.trim().isEmpty) return null;
      return (certPem: cert, keyPem: key, raw: raw);
    } catch (_) {
      debugPrint('[PerDeviceCert] CA 存储损坏，需显式重新生成并安装');
      return null;
    }
  }

  Future<bool> _ensureCaCert() async {
    final dir = await _certsDir();
    final bundle = File('${dir.path}/ca.json');
    if (isLoaded) {
      // 跨实例/跨 isolate 场景下另一实例可能已 reset() 或替换 ca.json：
      // 队列内校验磁盘现状一致才复用内存缓存，一旦删除或变更立即失效重读。
      if (await _isMemoryCacheFresh(bundle)) return true;
      _invalidateMemoryCache();
    }

    return _withDirectoryLock(dir, () async {
      if (isLoaded) {
        if (await _isMemoryCacheFresh(bundle)) return true;
        _invalidateMemoryCache();
      }

      final certFile = File('${dir.path}/ca.crt');
      final keyFile = File('${dir.path}/ca.key');
      String cert;
      String key;
      String encodedRaw;

      if (await bundle.exists()) {
        // 损坏时保留现场，不能悄悄换掉用户已经安装到系统的信任锚点。
        final loaded = await _readBundle(bundle);
        if (loaded == null) return false;
        cert = loaded.certPem;
        key = loaded.keyPem;
        encodedRaw = loaded.raw;
      } else {
        final hasCert = await certFile.exists();
        final hasKey = await keyFile.exists();
        if (hasCert != hasKey) {
          debugPrint('[PerDeviceCert] CA 证书与私钥文件不完整');
          return false;
        }
        var migratedLegacy = false;
        if (hasCert) {
          cert = await certFile.readAsString();
          key = await keyFile.readAsString();
          if (cert.trim().isEmpty || key.trim().isEmpty) return false;
          migratedLegacy = true;
        } else {
          final result = await _generateCaMaterial();
          if (result == null) {
            debugPrint('[PerDeviceCert] CA 生成失败');
            return false;
          }
          // 异步生成期间若磁盘外部出现了 ca.json（含损坏 bundle）或旧格式材料，
          // 绝不静默覆写磁盘信任锚点，按磁盘现有现场重新判定。
          if (await bundle.exists()) {
            final loaded = await _readBundle(bundle);
            if (loaded == null) return false;
            _publishLoaded(
              certPem: loaded.certPem,
              keyPem: loaded.keyPem,
              raw: loaded.raw,
            );
            return true;
          }
          final legacyCertNow = await certFile.exists();
          final legacyKeyNow = await keyFile.exists();
          if (legacyCertNow || legacyKeyNow) {
            if (legacyCertNow != legacyKeyNow) {
              debugPrint('[PerDeviceCert] CA 证书与私钥文件不完整');
              return false;
            }
            cert = await certFile.readAsString();
            key = await keyFile.readAsString();
            if (cert.trim().isEmpty || key.trim().isEmpty) return false;
            migratedLegacy = true;
          } else {
            cert = result.certPem;
            key = result.keyPem;
          }
        }
        await dir.create(recursive: true);
        final legacyTempPath = '${bundle.path}.tmp';
        if (await Directory(legacyTempPath).exists()) {
          throw FileSystemException('CA 临时路径被目录占用', legacyTempPath);
        }
        encodedRaw = jsonEncode({'version': 1, 'certPem': cert, 'keyPem': key});
        final temporary = File(_uniqueTempPath(bundle.path));
        var renamed = false;
        try {
          await temporary.writeAsString(encodedRaw, flush: true);
          // 原子发布前最终确认未被外部写入损坏/合法 bundle，避免覆盖已有信任锚点。
          if (await bundle.exists()) {
            final loaded = await _readBundle(bundle);
            if (loaded == null) return false;
            _publishLoaded(
              certPem: loaded.certPem,
              keyPem: loaded.keyPem,
              raw: loaded.raw,
            );
            return true;
          }
          await temporary.rename(bundle.path);
          renamed = true;
        } finally {
          if (!renamed && await temporary.exists()) {
            try {
              await temporary.delete();
            } catch (_) {}
          }
        }
        // 新格式原子保存整对材料，旧格式仅在成功迁移后清理。
        if (migratedLegacy) {
          if (await certFile.exists()) await certFile.delete();
          if (await keyFile.exists()) await keyFile.delete();
        }
      }

      _publishLoaded(certPem: cert, keyPem: key, raw: encodedRaw);
      debugPrint('[PerDeviceCert] CA 证书与私钥已就绪');
      return true;
    });
  }

  static const _profileChannel = MethodChannel('com.fluxdo/profile_install');

  /// 通过原生层安装描述文件
  ///
  /// 原生层启动 HTTP server + 后台保活 + 打开 Safari 下载 .mobileconfig
  Future<bool> installProfile() async {
    final ok = await ensureCaCert();
    if (!ok) return false;

    try {
      final cert = _certPem;
      if (cert == null) return false;
      final mobileconfig = _buildMobileConfig(cert);
      final success = await _profileChannel.invokeMethod<bool>(
        'installProfile',
        mobileconfig,
      );
      debugPrint('[PerDeviceCert] 原生安装结果: $success');
      return success ?? false;
    } catch (e) {
      debugPrint('[PerDeviceCert] 描述文件安装失败: $e');
      return false;
    }
  }

  /// 检查用户是否已标记证书为已安装
  Future<bool> isCertInstalled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_certInstalledKey) ?? false;
  }

  /// 标记证书为已安装
  Future<void> markCertInstalled() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_certInstalledKey, true);
  }

  /// 清除已安装标记（用于重新安装）
  Future<void> clearCertInstalled() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_certInstalledKey);
  }

  /// 重置内存状态并删除已有证书文件，下次 ensureCaCert 会重新生成
  Future<void> reset() => _serialized(() async {
    _invalidateMemoryCache();
    await clearCertInstalled();
    try {
      final dir = await _certsDir();
      if (!await dir.exists()) return;
      await _withDirectoryLock(dir, () async {
        final certFile = File('${dir.path}/ca.crt');
        final keyFile = File('${dir.path}/ca.key');
        final bundle = File('${dir.path}/ca.json');
        final temporary = File('${bundle.path}.tmp');
        if (await bundle.exists()) await bundle.delete();
        if (await temporary.exists()) await temporary.delete();
        await for (final entity in dir.list()) {
          if (entity is File && entity.path.endsWith('.tmp')) {
            await entity.delete();
          }
        }
        if (await certFile.exists()) await certFile.delete();
        if (await keyFile.exists()) await keyFile.delete();
      });
    } catch (_) {}
  });

  Future<Directory> _certsDir() async {
    if (_directoryProvider != null) return _directoryProvider!();
    final appSupport = await getApplicationSupportDirectory();
    return Directory('${appSupport.path}/certs');
  }

  /// 生成 .mobileconfig XML
  String _buildMobileConfig(String certPem) {
    // 从 PEM 中提取 base64 编码的证书数据
    final lines = certPem.split('\n')
        .where((line) => !line.startsWith('-----') && line.trim().isNotEmpty)
        .join('');

    return '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>PayloadContent</key>
    <array>
        <dict>
            <key>PayloadCertificateFileName</key>
            <string>DOH_Proxy_CA.cer</string>
            <key>PayloadContent</key>
            <data>$lines</data>
            <key>PayloadDescription</key>
            <string>DOH Proxy CA Certificate</string>
            <key>PayloadDisplayName</key>
            <string>DOH Proxy CA</string>
            <key>PayloadIdentifier</key>
            <string>com.fluxdo.doh-proxy-ca.cert</string>
            <key>PayloadType</key>
            <string>com.apple.security.root</string>
            <key>PayloadUUID</key>
            <string>A1B2C3D4-E5F6-7890-ABCD-EF1234567890</string>
            <key>PayloadVersion</key>
            <integer>1</integer>
        </dict>
    </array>
    <key>PayloadDescription</key>
    <string>安装此证书以启用 DOH Proxy 的 HTTPS 拦截功能</string>
    <key>PayloadDisplayName</key>
    <string>DOH Proxy CA</string>
    <key>PayloadIdentifier</key>
    <string>com.fluxdo.doh-proxy-ca</string>
    <key>PayloadRemovalDisallowed</key>
    <false/>
    <key>PayloadType</key>
    <string>Configuration</string>
    <key>PayloadUUID</key>
    <string>F1E2D3C4-B5A6-7890-1234-567890ABCDEF</string>
    <key>PayloadVersion</key>
    <integer>1</integer>
</dict>
</plist>''';
  }
}
