import assert from 'node:assert/strict';
import {test} from 'node:test';
import {mobileMatrix} from './bridge_mobile.mjs';
import {changedPaths} from './changed_paths.mjs';

const android = 'android/app/src/main/kotlin/com/github/lingyan000/fluxdo/NetCoreBridge.kt';
const ios = 'ios/Runner/AppDelegate.swift';
const selected = paths => mobileMatrix(paths).include.map(row => row.platform).sort();

test('Android 宿主和安装脚本只选择 Android，多个输入仅生成一项', () => {
  for (const file of [android, 'android/app/src/main/AndroidManifest.xml',
    'android/app/build.gradle.kts', 'tool/bridge/android_smoke.sh']) {
    assert.deepEqual(selected([file, 'ios/Runner/Assets.xcassets/Icon.png']), ['android'], file);
  }
  assert.deepEqual(mobileMatrix([android, 'tool/bridge/android_smoke.sh']).include, [
    {platform: 'android', os: 'ubuntu-24.04', targets: 'x86_64-linux-android'},
  ]);
});

test('iOS 宿主和链接配置只选择 iOS，并保留设备和模拟器两个目标', () => {
  for (const file of [ios, 'ios/Runner/Host/Bridge.mm', 'ios/Runner.xcodeproj/project.pbxproj',
    'ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme',
    'ios/Flutter/Release.xcconfig', 'ios/Runner/Info.plist', 'ios/Runner/Runner-Bridging-Header.h']) {
    assert.deepEqual(selected([file, 'android/app/src/main/res/values/colors.xml']), ['ios'], file);
  }
  assert.deepEqual(mobileMatrix([ios]).include, [
    {platform: 'ios', os: 'macos-15', targets: 'aarch64-apple-ios,aarch64-apple-ios-sim'},
  ]);
});

test('共享宿主、双端改动、手动运行和首次推送都检查两端', () => {
  for (const paths of [[android, ios], ['tool/bridge/mobile_smoke.sh'], ['tool/bridge/smoke.dart'],
    ['tool/_native_artifacts.dart'],
    ['lib/services/native/fluxdo_core_library.dart'], ['tool/bridge/pubspec.yaml'],
    ['.github/workflows/native-bridge.yaml'],
    changedPaths({event: 'workflow_dispatch'}), changedPaths({event: 'push', base: '0'.repeat(40)})]) {
    assert.deepEqual(selected(paths), ['android', 'ios']);
  }
});

test('桌面、网络业务、常规核心实现和空差异不占用模拟器', () => {
  assert.deepEqual(selected([]), []);
  assert.deepEqual(selected(['macos/Runner/NetCoreLibraryHost.swift', 'windows/runner/main.cpp',
    'core/net_core/src/ffi.rs', 'lib/services/network/core/net_core_service.dart',
    'test/architecture/native_exports_test.dart', 'tool/bridge/README.md']), []);
});

test('重命名按删除和新增两端选取宿主，文件名中的换行不切分路径', () => {
  const paths = changedPaths({event: 'pull_request', base: 'base', head: 'head', git: args => {
    assert.ok(args.includes('--no-renames'));
    assert.ok(args.includes('-z'));
    assert.ok(args.includes('base...head'));
    return [android, ios, 'docs/line\nbreak.md', ''].join('\0');
  }});
  assert.equal(paths.length, 3);
  assert.deepEqual(selected(paths), ['android', 'ios']);
});
