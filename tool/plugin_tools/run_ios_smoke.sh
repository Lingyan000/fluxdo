#!/usr/bin/env bash
set -euo pipefail

device=${1:?请提供已经启动的 iOS 模拟器标识}
bundle=com.example.pluginMobileSmoke
console_pid=''

cleanup() {
  xcrun simctl terminate "$device" "$bundle" >/dev/null 2>&1 || true
  if [[ -n "$console_pid" ]]; then
    kill "$console_pid" >/dev/null 2>&1 || true
    wait "$console_pid" 2>/dev/null || true
  fi
}
trap cleanup EXIT

flutter build ios --simulator --debug --target integration_test/runtime_test.dart \
  --dart-define=INTEGRATION_TEST_SHOULD_REPORT_RESULTS_TO_NATIVE=false \
  2>&1 | tee ios-build.log
xcrun simctl install "$device" build/ios/iphonesimulator/Runner.app

# 保留控制台，并按本次启动时间查询历史日志，避免系统日志订阅丢失启动通知。
launch_time=$(date '+%Y-%m-%d %H:%M:%S')
xcrun simctl launch --console "$device" "$bundle" \
  --enable-dart-profiling --disable-vm-service-publication \
  --enable-checked-mode --verify-entry-points > ios-console.log 2>&1 &
console_pid=$!

vm_service=''
startup_deadline=$((SECONDS + 120))
while ((SECONDS < startup_deadline)); do
  vm_service=$(sed -nE \
    's#.*The Dart VM service is listening on (http://(127\.0\.0\.1|\[::1\]):[0-9]+/[^[:space:]]*).*#\1#p' \
    ios-console.log | head -n 1)
  if [[ -z "$vm_service" ]]; then
    xcrun simctl spawn "$device" log show --start "$launch_time" --style compact \
      --predicate 'process == "Runner" AND eventMessage CONTAINS "The Dart VM service is listening on"' \
      > ios-vm-service.log 2>&1
    vm_service=$(sed -nE \
      's#.*The Dart VM service is listening on (http://(127\.0\.0\.1|\[::1\]):[0-9]+/[^[:space:]]*).*#\1#p' \
      ios-vm-service.log | tail -n 1)
  fi
  if [[ -n "$vm_service" ]]; then
    break
  fi
  if ! kill -0 "$console_pid" 2>/dev/null; then
    cat ios-console.log
    echo '模拟器应用在提供调试地址前退出' >&2
    exit 1
  fi
  sleep 1
done
if [[ -z "$vm_service" ]]; then
  cat ios-console.log
  echo '120 秒内未取得模拟器应用的调试地址' >&2
  exit 1
fi

# 官方驱动执行相同的设备测试，失败状态透传；不依赖日志文本推断测试通过。
flutter drive --no-pub --driver test_driver/runtime_test.dart \
  --target integration_test/runtime_test.dart --use-existing-app "$vm_service" \
  --device-id "$device" --timeout 180 2>&1 | tee ios-smoke.log
