#!/usr/bin/env bash
set -euo pipefail

arch=$1
target=$2
apk=build/app/outputs/flutter-apk/app-release.apk
dart tool/flutterw.dart build apk --release --target-platform "$target" --split-debug-info=build/symbols
library="$(mktemp)"
trap 'rm -f "$library"' EXIT
unzip -p "$apk" "lib/$arch/libfluxdo_core.so" > "$library"
PATH="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin:$PATH" \
  dart tool/bridge/check_exports.dart android "$arch" "$library"
cmp -s core/net_core/certs/ca.der android/app/src/main/res/raw/proxy_ca.der
cmp -s core/net_core/certs/ca.crt assets/certs/proxy_ca.pem
mkdir -p dist
mv "$apk" "dist/fluxdo-$arch.apk"
