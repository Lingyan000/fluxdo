"""根据本次发布和 gh-pages 的历史版本生成 AltStore 源。"""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import shutil
import subprocess

from release import Version


def load_source():
    # 网络失败必须中止，仅首次部署才可从空模板开始。
    branch = subprocess.check_output(["git", "ls-remote", "--heads", "origin", "gh-pages"])
    if branch:
        subprocess.run(["git", "fetch", "--depth=1", "--no-tags", "origin", "gh-pages"], check=True)
        if subprocess.check_output(["git", "ls-tree", "--name-only", "FETCH_HEAD", "source.json"]):
            return json.loads(subprocess.check_output(["git", "show", "FETCH_HEAD:source.json"]))
    return json.loads(Path("altstore/source.json").read_text(encoding="utf-8"))


def update_source(source, tag, size, notes):
    version = Version.from_tag(tag)
    if version is None or version.prerelease or size <= 0:
        raise ValueError("AltStore 需要正式版标签和有效的 IPA 大小")
    description = ""
    for paragraph in notes.strip().split("\n\n"):
        if len(description) + len(paragraph) + 2 > 1500:
            break
        description += paragraph + "\n\n"

    app, = source["apps"]
    entry = {
        "version": tag[1:],
        "date": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "downloadURL": f"https://github.com/lingyan000/fluxdo/releases/download/{tag}/fluxdo-unsigned.ipa",
        "size": size,
        "localizedDescription": description.strip(),
    }
    # 旧工作流晚完成或单独重试时，仍让最新版本排在首位。
    versions = {v["version"]: v for v in app["versions"]}
    versions[entry["version"]] = entry
    app["versions"] = sorted(
        versions.values(), key=lambda v: Version.from_tag("v" + v["version"]).precedence, reverse=True,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--size", type=int, required=True)
    args = parser.parse_args()
    source = load_source()
    update_source(source, args.tag, args.size, Path("release_notes.txt").read_text(encoding="utf-8"))
    icons = Path("ios/Runner/Assets.xcassets/AppIcon.appiconset")
    icon = next(p for p in sorted(icons.glob("*1024*.png")) if "dark" not in p.name.lower())
    dest = Path("gh-pages-deploy")
    dest.mkdir(exist_ok=True)
    shutil.copyfile(icon, dest / "icon.png")
    (dest / "source.json").write_text(json.dumps(source, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
