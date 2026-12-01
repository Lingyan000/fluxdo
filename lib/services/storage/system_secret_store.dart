import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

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

  final FlutterSecureStorage _secureStorage;
  final Map<String, String> _memoryFallback = {};

  @override
  Future<String?> read(SecretKey key) async {
    try {
      final value = await _secureStorage.read(key: key.storageKey);
      if (value != null) {
        _memoryFallback.remove(key.storageKey);
        return value;
      }
      final migrated = await _migrateLegacyValue(key);
      return migrated ?? _memoryFallback[key.storageKey];
    } catch (error) {
      return _handleReadFailure(key, error);
    }
  }

  @override
  Future<void> write(SecretKey key, String value) async {
    try {
      await _secureStorage.write(key: key.storageKey, value: value);
      _memoryFallback.remove(key.storageKey);
    } catch (error) {
      if (key.fallbackPolicy == SecretFallbackPolicy.memoryOnly) {
        _logMemoryFallback('write', key, error);
        _memoryFallback[key.storageKey] = value;
        return;
      }
      throw _exception('write', key, error);
    }
  }

  @override
  Future<void> delete(SecretKey key) async {
    _memoryFallback.remove(key.storageKey);
    try {
      await _secureStorage.delete(key: key.storageKey);
      for (final legacyKey in key.legacyKeys) {
        await _secureStorage.delete(key: legacyKey);
      }
    } catch (error) {
      if (key.fallbackPolicy == SecretFallbackPolicy.memoryOnly) {
        _logMemoryFallback('delete', key, error);
        return;
      }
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
      final keys = await _localKeychainKeys(scope);
      if (keys == null) {
        final all = await _secureStorage.readAll();
        result.addEntries(
          all.entries.where((e) => e.key.startsWith(scope.storagePrefix)),
        );
      } else {
        for (final key in keys) {
          final value = await _secureStorage.read(key: key);
          if (value != null) result[key] = value;
        }
      }
      return result;
    } catch (error) {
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

  @override
  Future<void> deleteScope(SecretScope scope) async {
    _memoryFallback.removeWhere(
      (key, _) => key.startsWith(scope.storagePrefix),
    );
    try {
      final keys =
          await _localKeychainKeys(scope) ??
          (await _secureStorage.readAll()).keys.where(
            (key) => key.startsWith(scope.storagePrefix),
          );
      for (final key in keys.toList()) {
        await _secureStorage.delete(key: key);
      }
    } catch (error) {
      throw SecretStoreException(
        operation: 'deleteScope',
        key: scope.storagePrefix,
        cause: error,
      );
    }
  }

  @override
  Future<SecretStoreAvailability> checkAvailability() async {
    try {
      await _secureStorage.read(key: 'fluxdo:system:device:availability_probe');
      return SecretStoreAvailability.available;
    } catch (_) {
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
    debugPrint(
      '[SystemSecretStore] $operation(${key.storageKey}) failed; '
      'using memory-only fallback: $error',
    );
  }
}
