"""在准备目录、打包容器路径不同时，验证 Flutter 仍能找到打过补丁的插件。"""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parent


class PluginLinksTest(unittest.TestCase):
    def test_relocate_and_link(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            config = root / ".dart_tool" / "package_config.json"
            config.parent.mkdir()
            config.write_text('{"packages":[]}', encoding="utf-8")
            paths = (
                ".pub-cache/hosted/pub.dev/hosted-1.0",
                "packages/workspace",
                ".tooling/patched_packages/patched",
            )
            plugins = []
            for path in paths:
                (root / path / "linux").mkdir(parents=True)
                plugins.append({"name": Path(path).name, "path": f"/build/{path}/"})
            metadata = root / ".flutter-plugins-dependencies"
            metadata.write_text(json.dumps({"plugins": {"linux": plugins}}), encoding="utf-8")

            for script in ("relocate_staged_pub_metadata.py", "rebuild_linux_plugin_symlinks.py"):
                subprocess.run([sys.executable, SCRIPTS / script, root], check=True)

            links = root / "linux/flutter/ephemeral/.plugin_symlinks"
            for path in paths:
                link = links / Path(path).name
                self.assertFalse(link.readlink().is_absolute())
                self.assertEqual(link.resolve(strict=True), root / path)


if __name__ == "__main__":
    unittest.main()
