#!/usr/bin/env python3

from __future__ import annotations

import json
import os
import shutil
import sys
from pathlib import Path


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: rebuild_linux_plugin_symlinks.py <source-tree-root>", file=sys.stderr)
        return 1

    source_tree_root = Path(sys.argv[1]).resolve()
    plugin_file = source_tree_root / ".flutter-plugins-dependencies"
    symlink_dir = source_tree_root / "linux" / "flutter" / "ephemeral" / ".plugin_symlinks"

    if not plugin_file.is_file():
        raise SystemExit(f"missing plugin metadata: {plugin_file}")

    data = json.loads(plugin_file.read_text(encoding="utf-8"))
    linux_plugins = data.get("plugins", {}).get("linux", [])

    if symlink_dir.exists():
        shutil.rmtree(symlink_dir)
    symlink_dir.mkdir(parents=True, exist_ok=True)

    for plugin in linux_plugins:
        name = plugin["name"]
        # 上一步已将缓存、工作区和补丁包统一迁到暂存树，避免再次猜测原始路径。
        target = Path(plugin["path"]).resolve()
        if not target.is_relative_to(source_tree_root):
            raise SystemExit(f"linux plugin target outside staged tree for {name}: {target}")
        if not target.is_dir():
            raise SystemExit(f"linux plugin target does not exist for {name}: {target}")

        link_path = symlink_dir / name
        relative_target = os.path.relpath(target, symlink_dir)
        os.symlink(relative_target, link_path)

    print(f"rebuilt {len(linux_plugins)} linux plugin symlink(s) in {symlink_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
