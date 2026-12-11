#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"

# 与 mise.toml / CI 共用项目固定版本，仍允许构建环境显式覆盖。
FLUTTER_VERSION="${FLUTTER_VERSION:-$(python3 -c 'import re,sys; text=open(sys.argv[1]).read(); m=re.search(r"^\s*flutter\s*=\s*\"([^\"]+)\"", text, re.M); assert m, "mise.toml missing flutter"; print(m.group(1))' "${PROJECT_ROOT}/mise.toml")}"
FLUTTER_ROOT="${FLUTTER_ROOT:-$HOME/flutter}"
FLUTTER_ARCHIVE="flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"
FLUTTER_URL="https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/${FLUTTER_ARCHIVE}"
DART_BIN="${FLUTTER_ROOT}/bin/cache/dart-sdk/bin/dart"

if ! command -v pacman >/dev/null 2>&1; then
  echo "This script currently supports Arch Linux builders only." >&2
  exit 1
fi

if [[ "$(id -u)" -eq 0 ]]; then
  SUDO=""
else
  SUDO="sudo"
fi

echo "==> Installing Arch Linux build dependencies"
${SUDO} pacman -Syu --noconfirm
${SUDO} pacman -S --noconfirm --needed \
  base-devel \
  clang \
  cmake \
  curl \
  file \
  git \
  gst-libav \
  gst-plugins-base \
  gst-plugins-good \
  gtk3 \
  alsa-lib \
  libepoxy \
  libsecret \
  mpv \
  ninja \
  pkgconf \
  python \
  wayland \
  wpewebkit \
  xz

if [[ ! -x "${HOME}/.cargo/bin/rustup" ]]; then
  echo "==> Installing rustup"
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain stable
fi

if [[ ! -x "${FLUTTER_ROOT}/bin/flutter" ]]; then
  echo "==> Downloading Flutter ${FLUTTER_VERSION}"
  mkdir -p "$(dirname "${FLUTTER_ROOT}")"
  curl -L "${FLUTTER_URL}" | tar -xJ -C "$(dirname "${FLUTTER_ROOT}")"
fi

export PATH="${HOME}/.cargo/bin:${FLUTTER_ROOT}/bin:${FLUTTER_ROOT}/bin/cache/dart-sdk/bin:${PATH}"

echo "==> Configuring git safe directories"
git config --global --add safe.directory "${FLUTTER_ROOT}"
git config --global --add safe.directory "${PROJECT_ROOT}"

echo "==> Toolchain versions"
flutter --version
dart --version
rustup show active-toolchain
cargo --version
rustc --version

echo "==> Preparing Flutter Linux build"
flutter config --enable-linux-desktop

cd "${PROJECT_ROOT}"

dart tool/flutter_sdk_patch.dart "${FLUTTER_ROOT}"
dart tool/package_patch.dart
flutter pub get

echo "==> Generating l10n"
dart tool/gen_l10n.dart

bash "${SCRIPT_DIR}/patch_plugins.sh"
dart tool/project_tasks.dart native:prepare linux --release

echo "==> Building Linux bundle"
CC=gcc CXX=g++ flutter build linux --release

echo "==> Bundling WPE runtime libraries"
bash "${SCRIPT_DIR}/bundle_runtime_libs.sh" "build/linux/x64/release/bundle"

echo "==> Verifying bundle dependencies"
bash "${SCRIPT_DIR}/check_bundle.sh" "build/linux/x64/release/bundle"

echo "==> Archiving bundle artifact"
mkdir -p .artifacts/linux
tar -C build/linux/x64/release -czf .artifacts/linux/fluxdo-linux-bundle.tar.gz bundle
