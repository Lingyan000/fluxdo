#!/usr/bin/env bash

set -euo pipefail

BUNDLE_DIR="${1:-}"

if [[ -z "${BUNDLE_DIR}" || ! -d "${BUNDLE_DIR}" ]]; then
  echo "Usage: $0 <bundle-dir>" >&2
  exit 1
fi

BUNDLE_LIB_DIR="$(cd "${BUNDLE_DIR}" && pwd -P)/lib"
PLUGIN_LIB="${BUNDLE_LIB_DIR}/libfluxdo_webview_plugin.so"

if [[ ! -f "${PLUGIN_LIB}" ]]; then
  echo "No fluxdo_webview Linux plugin found at ${PLUGIN_LIB}, skipping WPE bundling"
  exit 0
fi

declare -A SEEN=(["${PLUGIN_LIB}"]=1)
declare -a QUEUE=("${PLUGIN_LIB}")

should_skip_dependency() {
  local base_name="$1"

  # Skip glibc / loader.
  [[ "${base_name}" =~ ^(linux-vdso|ld-linux|ld-musl) ]] && return 0
  [[ "${base_name}" =~ ^lib(c|m|dl|pthread|rt|util|resolv|nsl|anl)\.so ]] && return 0

  # Skip libraries that should come from the Flatpak runtime / graphics stack.
  [[ "${base_name}" =~ ^lib(gio|glib|gobject|gmodule|gthread)-2\.0\.so ]] && return 0
  [[ "${base_name}" =~ ^lib(gtk-3|gdk-3|atk-1\.0|atspi|pango|pangocairo|pangoft2|cairo|cairo-gobject|harfbuzz|freetype|fontconfig|fribidi|pixman-1|epoxy|secret-1)\.so ]] && return 0
  [[ "${base_name}" =~ ^lib(X11|Xau|Xcomposite|Xcursor|Xdamage|Xdmcp|Xext|Xfixes|Xi|Xinerama|Xrandr|Xrender|Xtst|xcb|xkbcommon|wayland|EGL|GLX|GLdispatch|OpenGL|gbm|drm)\.so ]] && return 0
  [[ "${base_name}" =~ ^lib(stdc\+\+|gcc_s)\.so ]] && return 0

  return 1
}

while [[ "${#QUEUE[@]}" -gt 0 ]]; do
  CURRENT="${QUEUE[0]}"
  QUEUE=("${QUEUE[@]:1}")

  while read -r resolved_path; do
    [[ -n "${resolved_path}" ]] || continue

    base_name="${resolved_path##*/}"

    if should_skip_dependency "${base_name}"; then
      continue
    fi

    # 同一个库复制进产物后会从新路径被再次解析，统一按目标路径去重。
    target="${BUNDLE_LIB_DIR}/${base_name}"
    if [[ -n "${SEEN[${target}]:-}" ]]; then
      continue
    fi
    SEEN["${target}"]=1
    if [[ ! -e "${target}" ]]; then
      echo "==> Copying ${resolved_path}"
      cp -L -n "${resolved_path}" "${BUNDLE_LIB_DIR}/"
    fi
    QUEUE+=("${target}")
  done < <(
    LD_LIBRARY_PATH="${BUNDLE_LIB_DIR}${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}" \
      ldd "${CURRENT}" | awk '/=> \// { print $3 }'
  )
done
