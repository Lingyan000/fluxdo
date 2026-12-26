#!/usr/bin/env bash
# 只向选定的模拟器安装临时宿主，用 APK 自己的进程日志判断实际调用结果。
set -euo pipefail

serial="${1:-$(adb get-serialno)}"
[[ "$serial" == emulator-* ]] || { echo "请指定 Android 模拟器" >&2; exit 64; }
app=com.github.lingyan000.bridge_smoke
apk="${RUNNER_TEMP:?}/bridge_smoke/build/app/outputs/flutter-apk/app-release.apk"
adb -s "$serial" install -r "$apk"
adb -s "$serial" shell am start -W -S -n "$app/.MainActivity"
pid="$(adb -s "$serial" shell pidof -s "$app" | tr -d '\r')"
[[ "$pid" =~ ^[0-9]+$ ]]
for ((i=0; i<60; i++)); do
  logs="$(adb -s "$serial" logcat -d --pid="$pid" -v brief)"
  if [[ "$logs" == *FLUXDO_BRIDGE_OK* ]]; then
    echo "[OK] Android Release 宿主、JNI 与 Dart FFI 运行验证通过"
    exit 0
  fi
  sleep 1
done
echo "$logs" >&2
exit 1
