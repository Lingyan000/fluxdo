#!/usr/bin/env bash
# 复用已校验的临时宿主，模拟器启动和集成测试共用独立的超时预算。
set -euo pipefail

cd "${RUNNER_TEMP:?需要 CI 临时目录}/bridge_smoke"
test -s integration_test/bridge_test.dart
device="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(d["udid"] for runtime, rows in devices.items() if ".iOS-" in runtime
           for d in rows if d["name"].startswith("iPhone")))
')"
echo "启动 iOS 模拟器 $device"
xcrun simctl bootstatus "$device" -b
echo "运行桥接集成测试"
flutter test --no-pub --reporter expanded -d "$device" integration_test/bridge_test.dart
