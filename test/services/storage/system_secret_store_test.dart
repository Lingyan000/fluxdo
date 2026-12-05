import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/storage/secret_store.dart';
import 'package:fluxdo/services/storage/system_secret_store.dart';

class _FakeSecureStorage extends FlutterSecureStorage {
  _FakeSecureStorage({this.onRead, this.onWrite, this.onReadAll});

  final Future<String?> Function(String key)? onRead;
  final Future<void> Function(String key, String? value)? onWrite;
  final Future<Map<String, String>> Function()? onReadAll;
  final Map<String, String> values = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (onRead != null) return onRead!(key);
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (onWrite != null) {
      await onWrite!(key, value);
      return;
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    values.remove(key);
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (onReadAll != null) return onReadAll!();
    return Map<String, String>.from(values);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('系统安全存储支持读写和删除', () async {
    final store = SystemSecretStore();
    const key = SecretKey(namespace: 'test', name: 'secret');

    await store.write(key, 'value');
    expect(await store.read(key), 'value');

    await store.delete(key);
    expect(await store.read(key), isNull);
  });

  test('读取时自动迁移旧 SecureStorage Key', () async {
    FlutterSecureStorage.setMockInitialValues({'legacy_key': 'legacy-value'});
    final store = SystemSecretStore();
    const key = SecretKey(
      namespace: 'test',
      name: 'secret',
      legacyKeys: ['legacy_key'],
    );

    expect(await store.read(key), 'legacy-value');

    const storage = FlutterSecureStorage();
    expect(await storage.read(key: key.storageKey), 'legacy-value');
    expect(await storage.read(key: 'legacy_key'), isNull);
  });

  test('作用域清理不会影响其它账号', () async {
    final store = SystemSecretStore();
    const alice = SecretKey(
      namespace: 'auth',
      name: 'token',
      accountId: 'alice',
    );
    const bob = SecretKey(namespace: 'auth', name: 'token', accountId: 'bob');
    await store.write(alice, 'a');
    await store.write(bob, 'b');

    expect(
      await store.readScope(
        const SecretScope(namespace: 'auth', accountId: 'alice'),
      ),
      {alice.storageKey: 'a'},
    );

    await store.deleteScope(
      const SecretScope(namespace: 'auth', accountId: 'alice'),
    );

    expect(await store.read(alice), isNull);
    expect(await store.read(bob), 'b');
  });

  test('macOS 本地钥匙串按键名读取和清理插件授权范围', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('com.fluxdo/local_keychain');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final store = SystemSecretStore();
    const scope = SecretScope(namespace: 'metaverse_credentials:example.shop');
    const key = SecretKey(
      namespace: 'metaverse_credentials:example.shop',
      name: 'account',
    );
    const other = SecretKey(
      namespace: 'metaverse_credentials:example.other',
      name: 'account',
    );
    await store.write(key, 'fixture');
    await store.write(other, 'other');
    var queries = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'listKeys');
      expect(call.arguments, {
        'service': AppleOptions.defaultAccountName,
        'prefix': scope.storagePrefix,
      });
      queries++;
      return await store.read(key) == null ? <String>[] : [key.storageKey];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await store.readScope(scope), {key.storageKey: 'fixture'});
    await store.deleteScope(scope);
    await store.deleteScope(scope);
    expect(await store.readScope(scope), isEmpty);
    expect(await store.read(other), 'other');
    expect(queries, 4);
  });

  test('Android 默认模式按前缀列键和删键，不触发全库 readAll', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('com.fluxdo/android_secret_store');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const scope = SecretScope(namespace: 'metaverse_orders:example.shop');
    const key = SecretKey(
      namespace: 'metaverse_orders:example.shop',
      name: 'order_1',
    );
    const other = SecretKey(
      namespace: 'metaverse_orders:example.other',
      name: 'order_1',
    );
    final raw = <String, String>{
      key.storageKey: 'cipher_order_1',
      other.storageKey: 'cipher_other',
    };
    var readAllCalls = 0;
    var readCalls = 0;
    final fake = _FakeSecureStorage(
      onRead: (k) async {
        readCalls++;
        return raw[k];
      },
      onReadAll: () async {
        readAllCalls++;
        throw StateError('Android 不应回退到 readAll');
      },
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = Map<String, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'listKeys':
          final prefix = args['prefix'] as String;
          return raw.keys.where((k) => k.startsWith(prefix)).toList();
        case 'deleteByPrefix':
          final prefix = args['prefix'] as String;
          final before = raw.length;
          raw.removeWhere((k, _) => k.startsWith(prefix));
          return before - raw.length;
        case 'deleteKeys':
          final keys = (args['keys'] as List).cast<String>();
          var removed = 0;
          for (final k in keys) {
            if (raw.remove(k) != null) removed++;
          }
          return removed;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final store = SystemSecretStore(secureStorage: fake);
    expect(await store.readScope(scope), {key.storageKey: 'cipher_order_1'});
    expect(readCalls, 1);

    await store.deleteScope(scope);
    expect(raw.containsKey(key.storageKey), isFalse);
    expect(raw[other.storageKey], 'cipher_other');

    // 空作用域不触发单个 read 或 readAll。
    expect(await store.readScope(scope), isEmpty);
    expect(readCalls, 1);

    await store.delete(other);
    expect(raw, isEmpty);
    expect(readAllCalls, 0);
  });

  test('Android 初始化异常触发一次性重建并自动恢复并发请求', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('com.fluxdo/android_secret_store');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    var corrupted = true;
    var resets = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'resetCorruptedStorage') {
        resets++;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        corrupted = false;
        return {
          'clearedPrefs': ['FlutterSecureStorage', 'FlutterSecureKeyStorage'],
          'deletedAliases': ['pkg.FlutterSecureStoragePluginKeyOAEP'],
          'keystoreErrors': const <String>[],
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final fake = _FakeSecureStorage(
      onRead: (k) async {
        if (corrupted) {
          throw PlatformException(
            code: 'Exception encountered',
            message: 'UnrecoverableKeyException',
          );
        }
        return null;
      },
      onWrite: (k, v) async {
        if (corrupted) {
          throw PlatformException(
            code: 'Exception encountered',
            message: 'UnrecoverableKeyException',
          );
        }
      },
    );
    final store = SystemSecretStore(secureStorage: fake);
    const keyA = SecretKey(namespace: 'network', name: 'tls_a');
    const keyB = SecretKey(namespace: 'network', name: 'tls_b');

    final results = await Future.wait([store.read(keyA), store.read(keyB)]);
    expect(results, [null, null]);
    expect(resets, 1);
    await store.write(keyA, 'secret-value');
    expect(resets, 1);
  });

  test('Android 重建后仍不可用时仅尝试一次，且 deleteScope 依然不卡死', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('com.fluxdo/android_secret_store');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    var resets = 0;
    var scopeDeletes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'resetCorruptedStorage') {
        resets++;
        return {
          'clearedPrefs': ['FlutterSecureStorage'],
          'deletedAliases': const <String>[],
          'keystoreErrors': ['ProviderException'],
        };
      }
      if (call.method == 'deleteByPrefix') {
        scopeDeletes++;
        return 0;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final fake = _FakeSecureStorage(
      onRead: (_) async => throw PlatformException(
        code: 'Exception encountered',
        message: 'ProviderException: Keystore operation failed',
      ),
    );
    final store = SystemSecretStore(secureStorage: fake);
    const key = SecretKey(namespace: 'network', name: 'tls_ticket');

    await expectLater(store.read(key), throwsA(isA<SecretStoreException>()));
    await expectLater(store.read(key), throwsA(isA<SecretStoreException>()));
    expect(resets, 1);

    await store.deleteScope(
      const SecretScope(namespace: 'metaverse_orders:community.fluxdo.ldstore'),
    );
    expect(scopeDeletes, 1);
  });

  test('Android 原生通道未注册时优雅回退到 FlutterSecureStorage', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('com.fluxdo/android_secret_store');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, null);

    final store = SystemSecretStore();
    const scope = SecretScope(namespace: 'fallback_scope');
    const key = SecretKey(namespace: 'fallback_scope', name: 'token');
    await store.write(key, 'v');
    expect(await store.readScope(scope), {key.storageKey: 'v'});
    await store.deleteScope(scope);
    expect(await store.read(key), isNull);
  });
}
