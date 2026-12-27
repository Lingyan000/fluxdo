#!/usr/bin/env bash
set -euo pipefail

# Ubuntu 24.04 上的构建和打包测试共用同一套打包工具。
packaging=(desktop-file-utils dpkg-dev patchelf rpm)
aur=(makepkg pacman-package-manager libarchive-tools)
case "$1" in
  build)
    packages=("${packaging[@]}" clang cmake ninja-build llvm libclang-dev libgnutls28-dev pkg-config
      libgtk-3-dev libwebkitgtk-6.0-dev libsecret-1-dev libmpv-dev libasound2-dev
      libgstreamer-plugins-base1.0-dev libegl-dev libepoxy-dev libxi-dev libwayland-dev
      wayland-protocols libxkbcommon-dev libpixman-1-dev libdrm-dev file)
    ;;
  test) packages=("${packaging[@]}" "${aur[@]}" libgtk-3-0t64 libwebkitgtk-6.0-4 libmpv2) ;;
  webview) packages=(g++ pkg-config libwebkitgtk-6.0-dev dbus-x11 xvfb xauth apparmor-profiles) ;;
  manifests) packages=("${aur[@]}") ;;
  *) echo "用法: $0 build|test|webview|manifests" >&2; exit 2 ;;
esac
sudo apt-get update
sudo apt-get install -y --no-install-recommends "${packages[@]}"
