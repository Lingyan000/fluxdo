#!/usr/bin/env bash
set -euo pipefail

version=$1
arch=$FLUXDO_MACOS_ARCH
app=build/macos/Build/Products/Release/fluxdo.app
dart tool/flutterw.dart build macos --release --verbose \
  --build-name="${version%%[-+]*}" --dart-define="FLUXDO_RELEASE_VERSION=$version"
lipo -archs "$app/Contents/MacOS/fluxdo" | grep -qw "$arch"
dart tool/bridge/check_exports.dart macos "$arch" "$app/Contents/Frameworks/libfluxdo_core.dylib"
codesign --verify --deep --strict "$app"
# 配了证书就不允许静默回退到临时签名。
if [[ ${HAS_CODESIGN_CERT:-false} == true ]]; then
  signature=$(codesign -dvv "$app" 2>&1)
  if [[ "$signature" != *"Authority=FluxDO Code Signing"* || "$signature" == *"flags=0x2(adhoc)"* ]]; then
    echo "macOS 应用未使用预期的签名证书" >&2
    exit 1
  fi
fi

mkdir -p dist
config=$(mktemp ./dmg-config.XXXXXX)
trap 'rm -f "$config"' EXIT
cat > "$config" <<JSON
{
  "title": "Fluxdo",
  "contents": [
    { "x": 448, "y": 344, "type": "link", "path": "/Applications" },
    { "x": 192, "y": 344, "type": "file", "path": "$app" }
  ],
  "window": { "size": { "width": 660, "height": 500 } }
}
JSON
appdmg "$config" "dist/fluxdo-macos-$arch.dmg"
