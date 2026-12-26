#!/usr/bin/env bash
# 在临时目录创建测试宿主，只嵌入本次编译的 Release 核心、正式加载器和生成绑定。
set -euo pipefail

platform="${1:?需要 android 或 ios}"
case "$platform" in
  android|ios) ;;
  *) exit 64 ;;
esac
root="$(pwd)"
host="${RUNNER_TEMP:?需要 CI 临时目录}/bridge_smoke"
mkdir "$host"
flutter create --empty --no-pub --platforms="$platform" --org com.github.lingyan000 \
  --project-name bridge_smoke "$host"

# 直接沿用桥接工具包的 SDK、ffi 和 FRB 版本，发布宿主不链接测试插件。
cat > "$host/pubspec.yaml" <<EOF
name: bridge_smoke
publish_to: none
environment:
$(grep '^  sdk:' tool/bridge/pubspec.yaml)
dependencies:
  flutter:
    sdk: flutter
$(grep -E '^  (ffi|flutter_rust_bridge):' tool/bridge/pubspec.yaml)
EOF
mkdir -p "$host/lib/services/native/generated/frb"
cp lib/services/native/{fluxdo_core_library,network_event_port,network_status_bridge,network_upload}.dart "$host/lib/services/native/"
cp lib/services/native/generated/frb/*.dart "$host/lib/services/native/generated/frb/"
cp lib/services/native/generated/{fluxdo_ffi,ffi_preflight}.g.dart "$host/lib/services/native/generated/"
# Flutter 将入口解析为 package URI，复制时仅重定位正式加载器和绑定的相对导入。
sed "s#^import '../../lib/#import 'package:bridge_smoke/#" tool/bridge/smoke.dart > "$host/lib/smoke.dart"
cat > "$host/lib/main.dart" <<'DART'
import 'package:flutter/widgets.dart';
import 'package:bridge_smoke/smoke.dart' show runBridgeSmoke;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await runBridgeSmoke();
  print('FLUXDO_BRIDGE_OK');
  runApp(const SizedBox.shrink());
}
DART

if [[ "$platform" == android ]]; then
  main="$host/android/app/src/main"
  kt="kotlin/com/github/lingyan000"
  mkdir -p "$main/jniLibs/x86_64" "$main/$kt/fluxdo" "$host/android/app/src/release"
  cp core/target/x86_64-linux-android/release/libfluxdo_core.so "$main/jniLibs/x86_64/"
  cp "android/app/src/main/$kt/fluxdo/NetCoreBridge.kt" "$main/$kt/fluxdo/"
  cat > "$main/$kt/bridge_smoke/MainActivity.kt" <<'KOTLIN'
package com.github.lingyan000.bridge_smoke

import android.os.Bundle
import com.github.lingyan000.fluxdo.NetCoreBridge
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        NetCoreBridge.initialize(applicationContext)
        super.onCreate(savedInstanceState)
    }
}
KOTLIN
  cat > "$host/android/app/src/release/AndroidManifest.xml" <<'XML'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />
</manifest>
XML
  (cd "$host" && flutter pub get && flutter build apk --release --no-pub --target-platform android-x64)
  unzip -p "$host/build/app/outputs/flutter-apk/app-release.apk" lib/x86_64/libfluxdo_core.so > "$host/packaged.so"
  dart tool/bridge/check_exports.dart android x86_64 "$host/packaged.so"
  # 模拟器由工作流在构建完成后启动。
  exit 0
fi

# 设备包和模拟器使用不同的静态库。强制保留 dyld 入口，并避免调试宿主将符号移到单独的 dylib。
for mode in Release Debug; do
  target=aarch64-apple-ios
  if [[ "$mode" == Debug ]]; then target=aarch64-apple-ios-sim; fi
  library="$root/core/target/$target/release/libfluxdo_core.a"
  test -s "$library"
  cat >> "$host/ios/Flutter/$mode.xcconfig" <<EOF

ENABLE_DEBUG_DYLIB = NO
OTHER_LDFLAGS = \$(inherited) -force_load "$library" -Wl,-export_dynamic -framework Security -framework CFNetwork -framework CoreFoundation -framework CoreText -framework CoreGraphics -lc++ -liconv
EOF
done
(cd "$host" && flutter pub get && flutter build ios --no-pub --release --no-codesign)
dart tool/bridge/check_exports.dart ios arm64 "$host/build/ios/iphoneos/Runner.app/Runner"

# 设备包完成后再加入模拟器的 Flutter 测试驱动。
cat >> "$host/pubspec.yaml" <<'EOF'
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter
EOF
mkdir -p "$host/integration_test"
cat > "$host/integration_test/bridge_test.dart" <<'DART'
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:bridge_smoke/smoke.dart' show runBridgeSmoke;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('加载发布核心并验证宿主重启', (_) async {
    await runBridgeSmoke();
  });
}
DART
(cd "$host" && flutter pub get)
device="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(d["udid"] for runtime, rows in devices.items() if ".iOS-" in runtime
           for d in rows if d["name"].startswith("iPhone")))
')"
xcrun simctl bootstatus "$device" -b
(cd "$host" && flutter test --no-pub -d "$device" integration_test/bridge_test.dart)
