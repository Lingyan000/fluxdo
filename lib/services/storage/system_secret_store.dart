import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../log/log_writer.dart';
import 'secret_store.dart';

/// 基于系统 Keychain / Keystore / Credential Store 的统一敏感数据存储。
///
/// 默认严格失败，不写入明文 SharedPreferences。确实允许可用性降级的数据
/// 可在 [SecretKey] 上声明 [SecretFallbackPolicy.memoryOnly]，降级内容只在
/// 当前进程存活。
class SystemSecretStore implements SecretStore {
  SystemSecretStore({FlutterSecureStorage? secureStorage})
    : _secureStorage =
          secureStorage ??
          const FlutterSecureStorage(
            mOptions: MacOsOptions(usesDataProtectionKeychain: false),
          );

  static final SystemSecretStore instance = SystemSecretStore();
  static const _localKeychain = MethodChannel('com.fluxdo/local_keychain');
  static const _androidSecretStore = MethodChannel(
    'com.fluxdo/android_secret_store',
  );
  static const _defaultAndroidPrefsName = 'FlutterSecureStorage';
  static const _defaultAndroidKeyPrefix =
      'VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg';

  final FlutterSecureStorage _secureStorage;
  final Map<String, String> _memoryFallback = {};
  bool _androidRecoveryAttempted = false;
  Future<bool>? _androidRecoveryFuture;

  @override
  Future<String?> read(SecretKey key) async {
    try {
      return await _runWithAndroidRecovery('read', key.storageKey, () async {
        final value = await _secureStorage.read(key: key.storageKey);
        if (value != null) {
          _memoryFallback.remove(key.storageKey);
          return value;
        }
        final migrated = await _migrateLegacyValue(key);
        return migrated ?? _memoryFallback[key.storageKey];
      });
    } catch (error) {
      return _handleReadFailure(key, error);
    }
  }

  @override
  Future<void> write(SecretKey key, String value) async {
    try {
      await _runWithAndroidRecovery('write', key.storageKey, () async {
        await _secureStorage.write(key: key.storageKey, value: value);
        _memoryFallback.remove(key.storageKey);
      });
    } catch (error) {
      if (key.fallbackPolicy == SecretFallbackPolicy.memoryOnly) {
        _logMemoryFallback('write', key, error);
        _memoryFallback[key.storageKey] = value;
        return;
      }
      _logStorageFailure('write', key.storageKey, error);
      throw _exception('write', key, error);
    }
  }

  @override
  Future<void> delete(SecretKey key) async {
    _memoryFallback.remove(key.storageKey);
    try {
      final targets = <String>[key.storageKey, ...key.legacyKeys];
      if (await _deleteAndroidKeys(targets)) return;
      await _runWithAndroidRecovery('delete', key.storageKey, () async {
        for (final target in targets) {
          await _secureStorage.delete(key: target);
        }
      });
    } catch (error) {
      if (key.fallbackPolicy == SecretFallbackPolicy.memoryOnly) {
        _logMemoryFallback('delete', key, error);
        return;
      }
      _logStorageFailure('delete', key.storageKey, error);
      throw _exception('delete', key, error);
    }
  }

  @override
  Future<Map<String, String>> readScope(SecretScope scope) async {
    try {
      final result = {
        for (final entry in _memoryFallback.entries)
          if (entry.key.startsWith(scope.storagePrefix)) entry.key: entry.value,
      };
      final keys =
          await _localKeychainKeys(scope) ?? await _androidScopeKeys(scope);
      if (keys == null) {
        final all = await _runWithAndroidRecovery(
          'readScope',
          scope.storagePrefix,
          () => _secureStorage.readAll(),
        );
        result.addEntries(
          all.entries.where((e) => e.key.startsWith(scope.storagePrefix)),
        );
      } else if (keys.isNotEmpty) {
        await _runWithAndroidRecovery('readScope', scope.storagePrefix, () async {
          for (final key in keys) {
            final value = await _secureStorage.read(key: key);
            if (value != null) result[key] = value;
          }
        });
      }
      return result;
    } catch (error) {
      _logStorageFailure('readScope', scope.storagePrefix, error);
      throw SecretStoreException(
        operation: 'readScope',
        key: scope.storagePrefix,
        cause: error,
      );
    }
  }

  /// macOS 本地钥匙串不支持一次返回所有密码的内容；先按服务和作用域列出键。
  Future<List<String>?> _localKeychainKeys(SecretScope scope) async {
    final options = _secureStorage.mOptions;
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.macOS ||
        options is! MacOsOptions ||
        options.usesDataProtectionKeychain ||
        options.synchronizable ||
        options.accountName == null) {
      return null;
    }
    final keys = await _localKeychain.invokeListMethod<String>('listKeys', {
      'service': options.accountName,
      'prefix': scope.storagePrefix,
    });
    if (keys == null ||
        keys.any((key) => !key.startsWith(scope.storagePrefix))) {
      throw StateError('钥匙串返回了无效的作用域键');
    }
    return keys;
  }

  ({String prefsName, String keyPrefix})? _androidCustomStorageConfig() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    final params = _secureStorage.aOptions.params;
    if (params['encryptedSharedPreferences'] == 'true') return null;
    if ((params['storageNamespace'] ?? '').isNotEmpty) return null;
    final rawPrefsName = params['sharedPreferencesName'] ?? '';
    final rawKeyPrefix = params['preferencesKeyPrefix'] ?? '';
    return (
      prefsName: rawPrefsName.isEmpty
          ? _defaultAndroidPrefsName
          : rawPrefsName,
      keyPrefix: rawKeyPrefix.isEmpty
          ? _defaultAndroidKeyPrefix
          : rawKeyPrefix,
    );
  }

  /// Android 默认自定义加密模式下，键名明文存在 SharedPreferences 中，
  /// 直接按前缀列键可避免 readAll() 全库解密与连带清空其他业务密钥。
  Future<List<String>?> _androidScopeKeys(SecretScope scope) async {
    final config = _androidCustomStorageConfig();
    if (config == null) return null;
    try {
      final keys = await _androidSecretStore.invokeListMethod<String>(
        'listKeys',
        {
          'prefsName': config.prefsName,
          'keyPrefix': config.keyPrefix,
          'prefix': scope.storagePrefix,
        },
      );
      if (keys == null ||
          keys.any((key) => !key.startsWith(scope.storagePrefix))) {
        throw StateError('安全存储返回了无效的作用域键');
      }
      return keys;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> _deleteAndroidKeys(List<String> keys) async {
    final config = _androidCustomStorageConfig();
    if (config == null) return false;
    try {
      await _androidSecretStore.invokeMethod<int>('deleteKeys', {
        'prefsName': config.prefsName,
        'keyPrefix': config.keyPrefix,
        'keys': keys,
      });
      return true;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> _deleteAndroidScope(SecretScope scope) async {
    final config = _androidCustomStorageConfig();
    if (config == null) return false;
    try {
      await _androidSecretStore.invokeMethod<int>('deleteByPrefix', {
        'prefsName': config.prefsName,
        'keyPrefix': config.keyPrefix,
        'prefix': scope.storagePrefix,
      });
      return true;
    } on MissingPluginException {
      return false;
    }
  }

  Future<T> _runWithAndroidRecovery<T>(
    String operation,
    String key,
    Future<T> Function() action,
  ) async {
    try {
      return await action();
    } catch (error) {
      if (!await _tryRecoverAndroidStorage(operation, key, error)) rethrow;
      return await action();
    }
  }

  /// flutter_secure_storage 在 Android 初始化阶段遇到 KeyStore 不可恢复异常
  /// （如 UnrecoverableKeyException / ProviderException）时会绕过 resetOnError
  /// 并永久失败。每个进程最多尝试一次受控重建。
  Future<bool> _tryRecoverAndroidStorage(
    String operation,
    String key,
    Object error,
  ) async {
    final config = _androidCustomStorageConfig();
    if (config == null ||
        error is! PlatformException ||
        error.code == 'INIT_FAILED') {
      return false;
    }
    final inFlight = _androidRecoveryFuture;
    if (inFlight != null) return inFlight;
    if (_androidRecoveryAttempted) return false;
    _androidRecoveryAttempted = true;
    final future = _performAndroidRecovery(config, operation, key, error);
    _androidRecoveryFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_androidRecoveryFuture, future)) {
        _androidRecoveryFuture = null;
      }
    }
  }

  Future<bool> _performAndroidRecovery(
    ({String prefsName, String keyPrefix}) config,
    String operation,
    String key,
    PlatformException error,
  ) async {
    _logStorageFailure(
      operation,
      key,
      error,
      event: 'secret_store_recovering',
      level: 'warning',
    );
    try {
      final summary = await _androidSecretStore.invokeMapMethod<String, Object?>(
        'resetCorruptedStorage',
        {'prefsName': config.prefsName},
      );
      LogWriter.instance.write({
        'type': 'storage',
        'event': 'secret_store_recovered',
        'level': 'info',
        'message': '已重建损坏的 Android 安全存储状态',
        'operation': operation,
        'key': key,
        if (summary != null) ...{
          'clearedPrefs': summary['clearedPrefs'],
          'deletedAliases': summary['deletedAliases'],
          'keystoreErrors': summary['keystoreErrors'],
        },
      }, inheritPluginContext: false);
      return true;
    } on MissingPluginException {
      return false;
    } catch (recoveryError) {
      _logStorageFailure(
        'resetCorruptedStorage',
        key,
        recoveryError,
        event: 'secret_store_recovery_failed',
      );
      return false;
    }
  }

  @override
  Future<void> deleteScope(SecretScope scope) async {
    _memoryFallback.removeWhere(
      (key, _) => key.startsWith(scope.storagePrefix),
    );
    try {
      if (await _deleteAndroidScope(scope)) return;
      final keys =
          await _localKeychainKeys(scope) ??
          (await _runWithAndroidRecovery(
            'deleteScope',
            scope.storagePrefix,
            () => _secureStorage.readAll(),
          )).keys.where((key) => key.startsWith(scope.storagePrefix));
      for (final key in keys.toList()) {
        await _secureStorage.delete(key: key);
      }
    } catch (error) {
      _logStorageFailure('deleteScope', scope.storagePrefix, error);
      throw SecretStoreException(
        operation: 'deleteScope',
        key: scope.storagePrefix,
        cause: error,
      );
    }
  }

  @override
  Future<SecretStoreAvailability> checkAvailability() async {
    const probeKey = 'fluxdo:system:device:availability_probe';
    try {
      await _runWithAndroidRecovery(
        'checkAvailability',
        probeKey,
        () => _secureStorage.read(key: probeKey),
      );
      return SecretStoreAvailability.available;
    } catch (error) {
      _logStorageFailure('checkAvailability', probeKey, error, level: 'warning');
      return SecretStoreAvailability.unavailable;
    }
  }

  Future<String?> _migrateLegacyValue(SecretKey key) async {
    for (final legacyKey in key.legacyKeys) {
      final value = await _secureStorage.read(key: legacyKey);
      if (value == null) continue;
      try {
        await _secureStorage.write(key: key.storageKey, value: value);
        await _secureStorage.delete(key: legacyKey);
      } catch (error) {
        if (key.fallbackPolicy != SecretFallbackPolicy.memoryOnly) rethrow;
        // 迁移写入失败时继续使用旧值，且不删除旧 Key，避免升级丢数据。
        _logMemoryFallback('migrate', key, error);
      }
      return value;
    }
    return null;
  }

  String? _handleReadFailure(SecretKey key, Object error) {
    if (key.fallbackPolicy == SecretFallbackPolicy.memoryOnly) {
      _logMemoryFallback('read', key, error);
      return _memoryFallback[key.storageKey];
    }
    _logStorageFailure('read', key.storageKey, error);
    throw _exception('read', key, error);
  }

  SecretStoreException _exception(
    String operation,
    SecretKey key,
    Object error,
  ) => SecretStoreException(
    operation: operation,
    key: key.storageKey,
    cause: error,
  );

  void _logMemoryFallback(String operation, SecretKey key, Object error) {
    _logStorageFailure(operation, key.storageKey, error, level: 'warning');
    debugPrint(
      '[SystemSecretStore] $operation(${key.storageKey}) failed; '
      'using memory-only fallback: $error',
    );
  }

  void _logStorageFailure(
    String operation,
    String key,
    Object error, {
    String event = 'secret_store_error',
    String level = 'error',
  }) {
    final fields = <String, dynamic>{
      'type': 'storage',
      'event': event,
      'level': level,
      'message': '系统安全存储操作失败',
      'operation': operation,
      'key': key,
      'causeType': error.runtimeType.toString(),
      'cause': _summarizeError(error),
    };
    if (error is PlatformException) {
      fields['causeCode'] = error.code;
    }
    LogWriter.instance.write(fields, inheritPluginContext: false);
  }

  static String _summarizeError(Object error) {
    String raw;
    if (error is PlatformException) {
      final message = error.message?.trim();
      final detailLine = error.details is String
          ? (error.details as String)
                .split(RegExp(r'[\r\n]+'))
                .map((line) => line.trim())
                .firstWhere((line) => line.isNotEmpty, orElse: () => '')
          : '';
      if (message != null && message.isNotEmpty) {
        raw = detailLine.isNotEmpty && !detailLine.contains(message)
            ? '$message | $detailLine'
            : message;
      } else if (detailLine.isNotEmpty) {
        raw = detailLine;
      } else {
        raw = error.code;
      }
    } else {
      raw = error.toString();
    }
    final compact = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    return compact.length <= 240 ? compact : '${compact.substring(0, 240)}…';
  }
}
