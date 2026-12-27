#!/usr/bin/env bash

set -euo pipefail

BUNDLE_DIR="${1:-}"

if [[ -z "${BUNDLE_DIR}" || ! -d "${BUNDLE_DIR}" ]]; then
  echo "Usage: $0 <bundle-dir> [--webview-only]" >&2
  exit 1
fi

REPORT_DIR=".artifacts/linux"
mkdir -p "${REPORT_DIR}"
REPORT_FILE="${REPORT_DIR}/ldd-report.txt"
>"${REPORT_FILE}"
RUNNER="${BUNDLE_DIR}/fluxdo"
HELPER="${BUNDLE_DIR}/libexec/fluxdo-webview"
if [[ "${2:-}" == "--webview-only" ]]; then
  export LD_LIBRARY_PATH="${BUNDLE_DIR}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
else
  # 原生包由桌面直接启动，不能依赖构建机的库搜索路径。
  unset LD_LIBRARY_PATH
fi

# ldd 会展开间接依赖，插件意外把 GTK 4 带进 Flutter 时也能发现。
check_dependencies() {
  local candidate="$1" libs
  if ! libs="$(LC_ALL=C ldd "${candidate}" 2>&1)"; then
    echo "${candidate}: ${libs}" >&2
    exit 1
  fi
  printf '== %s\n%s\n\n' "${candidate}" "${libs}" >> "${REPORT_FILE}"
  if [[ "${libs}" == *"not found"* ]]; then
    echo "Missing shared libraries in ${candidate}. See ${REPORT_FILE}" >&2
    exit 1
  fi
  if [[ "${candidate}" == "${HELPER}" ]]; then
    if [[ "${libs}" != *libwebkitgtk-6.0.so* || "${libs}" != *libgtk-4.so* || "${libs}" == *libgtk-3.so* ]]; then
      echo "Expected WebKitGTK 6.0 and GTK 4 in ${HELPER}" >&2
      exit 1
    fi
  elif [[ "${libs}" == *libgtk-4.so* || ( "${candidate}" == "${RUNNER}" && "${libs}" != *libgtk-3.so* ) ]]; then
    echo "Unexpected GTK dependencies in ${candidate}" >&2
    exit 1
  fi
}

for binary in "${RUNNER}" "${HELPER}"; do
  if [[ ! -x "${binary}" ]]; then
    echo "Missing executable: ${binary}" >&2
    exit 1
  fi
  check_dependencies "${binary}"
done

# 保证 C++ 异常展开先解析到完整的系统实现。
needed="$(LC_ALL=C readelf -d "${RUNNER}" | awk '/NEEDED/ {print $5}')"
if [[ "${needed}" != *libgcc_s.so.1*libflutter_linux_gtk.so* ]]; then
  echo "Expected libgcc_s before Flutter in ${RUNNER}" >&2
  exit 1
fi

# Flatpak 的其余依赖由运行时和已构建的模块提供。
if [[ "${2:-}" == "--webview-only" ]]; then
  exit 0
fi
while IFS= read -r -d '' candidate; do
  # 随包的静态工具没有动态依赖，ldd 检查它们会返回非零。
  if LC_ALL=C file -b "${candidate}" | grep -q 'ELF.*dynamically linked'; then
    check_dependencies "${candidate}"
  fi
done < <(
  find "${BUNDLE_DIR}" -maxdepth 1 -type f -perm /111 ! -name fluxdo -print0
  find "${BUNDLE_DIR}/lib" "${BUNDLE_DIR}/native" -type f \( -name '*.so' -o -name '*.so.*' \) -print0
)
