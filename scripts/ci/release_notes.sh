#!/usr/bin/env bash
set -euo pipefail

tag=$1
mode=$2
# git-cliff 的单个提交参数只认对象 ID，首次发版和完整日志不能直接传标签。
commit=$(git rev-parse --verify "refs/tags/$tag^{commit}")
extra=()
if [[ "$mode" == stable || "$mode" == changelog ]]; then
  extra=(--ignore-tags '^v[0-9]+\.[0-9]+\.[0-9]+-')
fi

# 远端贡献者信息不可用时保留原来的分组、链接和版本范围。
cliff() {
  if ! git cliff "$@"; then
    echo "::warning::在线生成失败，改用本地 Git 历史" >&2
    git cliff --offline "$@"
  fi
}

if [[ "$mode" == changelog ]]; then
  # 写入临时文件，生成失败时不能用残缺的内容覆盖原日志。
  out=$(mktemp)
  trap 'rm -f "$out"' EXIT
  cliff "$commit" "${extra[@]}" --output "$out"
  test -s "$out"
  cp "$out" CHANGELOG.md
  exit 0
fi

# --current 会把正式版范围缩短到最后一个 beta，需要显式选择基线。
stable=false
describe=(--tags --match 'v[0-9]*' --abbrev=0)
case "$mode" in
  stable)
    stable=true
    describe+=(--exclude='*-*')
    ;;
  prerelease) ;;
  *) echo "用法: $0 TAG stable|prerelease|changelog" >&2; exit 2 ;;
esac
previous=$(git describe "${describe[@]}" "$tag^" 2>/dev/null || true)
range=$commit
if [[ -n $previous ]]; then range="$previous..$tag"; fi
echo "发布说明范围 $range"
if ! cliff "$range" "${extra[@]}" --strip header --output release_notes.md ||
   ! cliff "$range" "${extra[@]}" --strip all --body "$(cat .github/cliff-plain.tera)" --output release_notes.txt; then
  echo "::warning::git-cliff 失败，改用相同提交范围的 git log"
  git log --no-merges --format='- %s' --invert-grep --grep='Update changelog' \
    --grep='Co-Authored-By: Release Script' --grep='^chore: bump version to ' "$range" > release_notes.md
  cp release_notes.md release_notes.txt
fi

python3 scripts/ci/compose_release_notes.py --tag "$tag" --stable "$stable"
sed "s/VERSION/${tag#v}/g" .github/release_template.md >> release_notes.md
