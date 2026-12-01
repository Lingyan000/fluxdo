import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/storage/secret_store.dart';
import 'package:fluxdo/services/storage/system_secret_store.dart';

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
}
