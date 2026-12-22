import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/data_management/data_backup_service.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_models.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/edge_select_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('节点优选备份', () {
    const enabled = EdgeSelectConstants.enabledKey;
    const atlas = EdgeSelectConstants.atlasKey;
    const url = EdgeSelectConstants.atlasUrlKey;
    const community = EdgeSelectConstants.communityKey;
    const stateKey = EdgeSelectConstants.stateKey;
    const custom = 'https://atlas.example.com/v1/routes';
    const old = 'https://previous.example.com/v1/routes';

    Future<SharedPreferences> device(Map<String, Object> values) {
      SharedPreferences.setMockInitialValues(values);
      return SharedPreferences.getInstance();
    }

    setUp(() {
      PackageInfo.setMockInitialValues(
        appName: 'FluxDO',
        packageName: 'fluxdo',
        version: '1.0.0',
        buildNumber: '1',
        buildSignature: '',
      );
    });

    test('只迁移用户设置，旧备份的节点和测速额度不覆盖本机状态', () async {
      const settings = {
        enabled: true,
        atlas: false,
        url: custom,
        community: false,
      };
      const oldState = '{"budget":{"auto":[1,2,3,4]}}';
      SharedPreferences.setMockInitialValues({...settings, stateKey: oldState});
      final backup = await DataBackupService.exportData(
        await SharedPreferences.getInstance(),
      );
      final data = backup['data'] as Map<String, dynamic>;
      expect(data.keys, unorderedEquals(settings.keys));

      // 模拟旧版导出的备份文件。
      data[stateKey] = <String, dynamic>{'type': 'String', 'value': oldState};
      const localState = '{"budget":{"auto":[5]}}';
      SharedPreferences.setMockInitialValues({stateKey: localState});
      final local = await SharedPreferences.getInstance();
      await DataBackupService.importData(local, backup);
      for (final entry in settings.entries) {
        expect(local.get(entry.key), entry.value, reason: entry.key);
      }
      expect(local.getString(stateKey), localState);
    });

    test('新备份保留默认设置，覆盖另一台设备的自定义地址和开关', () async {
      final backup = await DataBackupService.exportData(await device({}));
      final local = await device({
        enabled: true,
        atlas: false,
        url: old,
        community: false,
      });
      await DataBackupService.importData(local, backup);
      expect(local.getBool(enabled), isFalse);
      expect(local.getBool(atlas), isTrue);
      expect(local.getBool(community), isTrue);
      expect(local.getString(url), isNull);
    });

    test('旧备份只记总开关时，缺失项取默认值，不沿用目标设备的来源', () async {
      final local = await device({atlas: false, url: old, community: false});
      await DataBackupService.importData(local, {
        'data': {
          enabled: {'type': 'bool', 'value': true},
        },
      });
      expect(local.getBool(enabled), isTrue);
      expect(local.getBool(atlas), isTrue);
      expect(local.getBool(community), isTrue);
      expect(local.getString(url), isNull);
    });

    test('没有优选配置的旧备份不重置本机选项', () async {
      final local = await device({enabled: true, url: old, community: false});
      await DataBackupService.importData(local, {
        'data': {
          stateKey: {'type': 'String', 'value': '{}'},
          'theme_mode': {'type': 'String', 'value': 'dark'},
        },
      });
      expect(local.getBool(enabled), isTrue);
      expect(local.getString(url), old);
      expect(local.getBool(community), isFalse);
      expect(local.getString(stateKey), isNull);
      expect(local.getString('theme_mode'), 'dark');
    });

    test('正在恢复时导出，等整组写完再读取，不能备份临时关闭状态', () async {
      final backup = await DataBackupService.exportData(
        await device({enabled: true, url: custom, community: false}),
      );
      final local = await device({enabled: true, url: old});
      final prefs = EdgeSelectTestPreferences(
        local,
        delay: const Duration(milliseconds: 20),
      );
      final restore = DataBackupService.importData(prefs, backup);
      expect(local.getBool(enabled), isFalse);
      final export = DataBackupService.exportData(prefs);
      await restore;
      expect((await export)['data'], backup['data']);
    });

    test('配置类型不匹配时在写入前拒绝导入', () async {
      final local = await device({enabled: false, url: old});
      await expectLater(
        DataBackupService.importData(local, {
          'data': {
            enabled: {'type': 'bool', 'value': true},
            url: {'type': 'bool', 'value': false},
          },
        }),
        throwsFormatException,
      );
      expect(local.getBool(enabled), isFalse);
      expect(local.getString(url), old);
    });

    for (final throwOnWrite in [false, true]) {
      test('自定义地址写入${throwOnWrite ? "抛异常" : "返回 false"}时不启用默认来源', () async {
        final local = await device({});
        final writes = <String>[];
        final prefs = EdgeSelectTestPreferences(
          local,
          onWrite: (key) {
            writes.add(key);
            if (key != url || local.getString(url) == null) return true;
            if (throwOnWrite) throw StateError(custom);
            return false;
          },
        );
        await expectLater(
          DataBackupService.importData(prefs, {
            'data': {
              enabled: {'type': 'bool', 'value': true},
              url: {'type': 'String', 'value': custom},
            },
          }),
          throwsA(predicate((error) => !error.toString().contains(custom))),
        );
        expect(writes, contains(url));
        expect(local.getKeys(), isEmpty);
      });
    }

    test('恢复期间暂时关闭，写入中途失败后完整还原，包括被清除的地址', () async {
      const previous = {enabled: true, url: old, atlas: true, community: true};
      final backup = await DataBackupService.exportData(
        await device({enabled: true, atlas: false, community: false}),
      );
      final local = await device(previous);
      final activeUrls = <String?>[];
      final prefs = EdgeSelectTestPreferences(
        local,
        onWrite: (key) {
          if (local.getBool(enabled) == true) {
            activeUrls.add(local.getString(url));
          }
          return key != community || local.getBool(community) == true;
        },
      );
      await expectLater(
        DataBackupService.importData(prefs, backup),
        throwsException,
      );
      expect(activeUrls, [old]);
      for (final entry in previous.entries) {
        expect(local.get(entry.key), entry.value, reason: entry.key);
      }
    });

    test('最后开启失败时也撤销已写入的来源，回滚失败则保持关闭', () async {
      final backup = await DataBackupService.exportData(
        await device({enabled: true, url: custom, community: false}),
      );
      for (final rollbackFails in [false, true]) {
        final local = await device({enabled: true, url: old});
        var rejected = false;
        final prefs = EdgeSelectTestPreferences(
          local,
          onWrite: (key) {
            if (!rejected && key == enabled && local.getBool(enabled) == true) {
              rejected = true;
              return false;
            }
            return !(rollbackFails && rejected && key == url);
          },
        );
        await expectLater(
          DataBackupService.importData(prefs, backup),
          throwsException,
        );
        expect(rejected, isTrue);
        expect(local.getBool(enabled), !rollbackFails);
        expect(local.getString(url), old);
        expect(local.getBool(atlas), isNull);
        expect(local.getBool(community), isNull);
      }
    });
  });

  group('DataBackupService v2 反白名单', () {
    test('用户配置默认纳入(v1 白名单时代的漏备项)', () {
      const keys = [
        // v1 前缀白名单能覆盖的
        'pref_locale',
        'theme_mode',
        'seed_color',
        'read_later_items',
        // v1 漏备的重灾区(审计实锤)
        'font_family',
        'scheme_variant',
        'custom_colors',
        'web_bookmarks',
        'recent_emojis',
        'sticker_subscribed_groups',
        'sticker_recent_items',
        'upstream_proxy_protocol',
        'upstream_proxy_cipher',
        'shortcuts_custom',
        'profile_stats_config',
        'topic_new_subset',
        'auto_check_update',
        'notion_config_alice',
        'doh_enabled',
        'cdk_enabled',
        'ldc_enabled',
        // 被排除前缀误伤的真配置,精确回捞
        'sticker_market_base_url',
      ];
      for (final key in keys) {
        expect(
          DataBackupService.debugShouldBackup(key),
          isTrue,
          reason: '$key 应被备份',
        );
      }
    });

    test('缓存/会话/设备态/一次性标记被排除', () {
      const keys = [
        // 缓存/派生
        'ai_chat_session_messages_123',
        'ai_post_review_guidelines_cache',
        'current_user_cache',
        'current_user_cache_username',
        'recently_viewed_topics_v1',
        'user_summary_cache',
        'cdk_user_info',
        'ldc_user_info_username',
        'update_cache',
        'update_etag',
        'sticker_market_groups_cache',
        'bookmark_last_full_sync_42',
        'blob_image_cache_last_sweep',
        // 会话/凭证
        'linux_do_csrf_token',
        'linux_do_username',
        'auth_passive_logout_history_v1',
        'bg_shared_session_key',
        'one_time_password',
        // 设备/运行态
        'net_core_has_fallen_back',
        'vpn_suppressed_doh',
        'per_device_cert_installed',
        'cert_use_per_device',
        'window_x',
        // 一次性标记
        'onboarding_completed',
        'crashlytics_notice_shown',
        'ai_chat_guide_shown',
        'profile_stats_card_guide_shown',
        'cursor_swipe_hint_move_left',
        // 迁移标记(动态派生自 MigrationService)
        'image_cache_orphan_purge_v7',
        'emoji_blob_cache_v8',
        'cookie_clean_slate_v2',
        'cookie_domain_migration_v2',
      ];
      for (final key in keys) {
        expect(
          DataBackupService.debugShouldBackup(key),
          isFalse,
          reason: '$key 不应被备份',
        );
      }
    });
  });
}
