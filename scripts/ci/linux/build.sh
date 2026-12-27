#!/usr/bin/env bash
set -euo pipefail

export FLUXDO_SYSTEM_FFMPEG=1
dart tool/flutterw.dart build linux --release
dart tool/bridge/check_exports.dart linux x86_64 build/linux/x64/release/bundle/native/libfluxdo_core.so
python3 -m scripts.ci.linux.package --tag "$1" --output dist
