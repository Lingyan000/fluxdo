import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 应用链接配置守卫：系统点击 linux.do 及其子域名链接时能唤起 FluxDO。
void main() {
  test('Android 清单为 linux.do 与所有子域名注册自动验证的应用链接', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    final filters = RegExp(
      r'<intent-filter[^>]*android:autoVerify="true"[^>]*>[\s\S]*?</intent-filter>',
    ).allMatches(manifest).map((match) => match.group(0)!).toList();
    final linkFilters = filters
        .where(
          (filter) =>
              filter.contains('android.intent.action.VIEW') &&
              filter.contains('android.intent.category.BROWSABLE') &&
              filter.contains('android:scheme="https"'),
        )
        .toList();
    expect(linkFilters, isNotEmpty);
    final combined = linkFilters.join('\n');
    expect(combined, contains('android:host="linux.do"'));
    expect(combined, contains('android:host="*.linux.do"'));
    expect(
      RegExp(r'android:pathPrefix').hasMatch(combined),
      isFalse,
      reason: '话题、用户、分类、聊天等全部路径都应交给应用处理',
    );
  });

  test('Apple 平台关联域名覆盖主域名与所有子域名', () {
    for (final path in [
      'ios/Runner/Runner.entitlements',
      'macos/Runner/DebugProfile.entitlements',
      'macos/Runner/Release.entitlements',
    ]) {
      final plist = File(path).readAsStringSync();
      expect(
        plist,
        contains('com.apple.developer.associated-domains'),
        reason: path,
      );
      expect(
        plist,
        contains('<string>applinks:linux.do</string>'),
        reason: path,
      );
      expect(
        plist,
        contains('<string>applinks:*.linux.do</string>'),
        reason: path,
      );
    }
  });
}
