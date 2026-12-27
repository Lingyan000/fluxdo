#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
ARTIFACT_PATH="${PROJECT_ROOT}/.artifacts/flatpak/fluxdo-flatpak-source-tree.tar.gz"
CONTAINER_IMAGE="${FLATPAK_CI_IMAGE:-ghcr.io/flathub-infra/flatpak-github-actions:gnome-51}"
OUTPUT_BUNDLE="${PROJECT_ROOT}/fluxdo-linux-x86_64.flatpak"

if ! command -v docker >/dev/null 2>&1; then
  echo "docker is required" >&2
  exit 1
fi

cd "${PROJECT_ROOT}"

cleanup_generated_artifacts() {
  local paths=(
    flatpak/stage/source-tree
    flatpak_app
    repo
    "${OUTPUT_BUNDLE}"
  )

  if rm -rf "${paths[@]}" 2>/dev/null; then
    return
  fi

  echo "==> Falling back to container cleanup for root-owned build artifacts"
  docker run --rm \
    -v "${PROJECT_ROOT}:/workspace" \
    "${CONTAINER_IMAGE}" \
    sh -lc 'rm -rf /workspace/flatpak/stage/source-tree /workspace/flatpak_app /workspace/repo /workspace/fluxdo-linux-x86_64.flatpak'
}

if [[ "${SKIP_PREPARE:-0}" != "1" ]]; then
  export PUB_CACHE="${PUB_CACHE:-${PROJECT_ROOT}/.pub-cache}"
  bash "${SCRIPT_DIR}/prepare_source_tree.sh"
fi

if [[ ! -f "${ARTIFACT_PATH}" ]]; then
  echo "missing Flatpak source tree artifact: ${ARTIFACT_PATH}" >&2
  exit 1
fi

echo "==> Extracting staged source tree"
cleanup_generated_artifacts
mkdir -p flatpak/stage/source-tree
tar -xzf "${ARTIFACT_PATH}" -C flatpak/stage/source-tree

echo "==> Running Flatpak package build in ${CONTAINER_IMAGE}"
docker run --rm --privileged \
  -v "${PROJECT_ROOT}:/workspace" \
  -w /workspace \
  "${CONTAINER_IMAGE}" \
  bash -lc '
    set -euo pipefail
    flatpak --system remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    xvfb-run --auto-servernum flatpak-builder \
      --repo=repo \
      --disable-rofiles-fuse \
      --install-deps-from=flathub \
      --force-clean \
      --default-branch=stable \
      --arch=x86_64 \
      --ccache \
      --verbose \
      flatpak_app \
      flatpak/com.github.lingyan000.fluxdo.yml
    flatpak build-bundle repo fluxdo-linux-x86_64.flatpak com.github.lingyan000.fluxdo stable
  '

echo "Flatpak bundle ready:"
echo "  ${OUTPUT_BUNDLE}"
