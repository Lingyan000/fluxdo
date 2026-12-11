import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('迁移旧布尔开关，新键存在时直接沿用', () async {
    for (final (values, expected) in <(Map<String, Object>, IpPreference)>[
      ({}, IpPreference.auto),
      ({'doh_prefer_ipv6': false}, IpPreference.auto),
      ({'doh_prefer_ipv6': true}, IpPreference.preferIpv6),
      (
        {'doh_prefer_ipv6': true, 'network_ip_preference': 'prefer_ipv4'},
        IpPreference.preferIpv4,
      ),
    ]) {
      SharedPreferences.setMockInitialValues(values);
      final prefs = await SharedPreferences.getInstance();
      expect(await NetworkSettingsService.readIpPreference(prefs), expected);
      expect(prefs.getString('network_ip_preference'), expected.storageValue);
      await prefs.setBool('doh_prefer_ipv6', false);
      expect(await NetworkSettingsService.readIpPreference(prefs), expected);
    }
  });

  test('三态传入新旧核心，DoH 开关与系统代理配置复制均保留偏好', () {
    for (final enabled in [true, false]) {
      for (final preference in IpPreference.values) {
        final json = NetCoreConfig(enableDoh: enabled, ipPreference: preference)
            .copyWith(
              systemProxy: const NetCoreProxy(host: 'localhost', port: 8080),
            )
            .toJson();
        expect(json['ip_preference'], preference.storageValue);
        expect(json['prefer_ipv6'], preference == IpPreference.preferIpv6);
        expect(json['enable_doh'], enabled);
      }
    }
  });

  test('公网 IPv6 路由不可用时保留 IPv6 回环地址', () {
    final local = InternetAddress.loopbackIPv6;
    final v4 = InternetAddress.loopbackIPv4;
    final global = InternetAddress('2001:db8::1');
    for (final p in [IpPreference.auto, IpPreference.preferIpv4]) {
      expect(p.order([global, local], ipv6Available: false), [local]);
      expect(
        p.order([global, v4, local], ipv6Available: false),
        p == IpPreference.auto ? [local, v4] : [v4, local],
      );
    }
    expect(
      IpPreference.preferIpv6.order([global, v4, local], ipv6Available: false),
      [global, v4, local],
    );
  });

  test('双栈交错、IPv4 优先及 IPv6 单栈兜底', () {
    final a = InternetAddress('192.0.2.1');
    final b = InternetAddress('192.0.2.2');
    final x = InternetAddress('2001:db8::1');
    final y = InternetAddress('2001:db8::2');
    final mixed = [a, b, x, y];
    for (final p in IpPreference.values) {
      expect(
        p.order(mixed, ipv6Available: true),
        p == IpPreference.preferIpv4 ? [a, b, x, y] : [x, a, y, b],
      );
      expect(
        p.order(mixed, ipv6Available: false),
        p == IpPreference.preferIpv6 ? [x, a, y, b] : [a, b],
      );
      expect(p.order([x], ipv6Available: false), [x]);
    }
  });
}
