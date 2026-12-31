#!/usr/bin/env python3
"""Exercise manifest generation with fixtures and validate official schemas."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

from generate_distribution_manifests import REPOSITORY
from release import MACOS, installers


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--platform", choices=["macOS", "Windows"], help="仅验证当前平台的清单")
    args = parser.parse_args()
    generator = Path(__file__).with_name("generate_distribution_manifests.py")
    with tempfile.TemporaryDirectory() as directory:
        assets = Path(directory)
        hashes = {}
        for name in installers():
            data = f"Manifest validation fixture: {name}".encode()
            (assets / name).write_bytes(data)
            hashes[name] = hashlib.sha256(data).hexdigest()
        subprocess.run([
            sys.executable, str(generator), "--version", "1.0.0", "--assets", str(assets),
        ], check=True)
        with zipfile.ZipFile(assets / "fluxdo-package-managers.zip") as archive:
            if len(archive.namelist()) != 5:
                raise ValueError("Expected one Cask, one PKGBUILD and three WinGet manifests")
            archive.extractall(args.output)
        invalid = subprocess.run([
            sys.executable, str(generator), "--version", "1.0.0-beta.1", "--assets", str(assets),
        ], capture_output=True)
        if invalid.returncode == 0:
            raise ValueError("Prerelease version was accepted")

    pkgbuild = (args.output / "aur/fluxdo-bin/PKGBUILD").read_text(encoding="utf-8")
    if "pkgver=1.0.0\n" not in pkgbuild or hashes["fluxdo-linux-x86_64.deb"] not in pkgbuild:
        raise ValueError("AUR version or checksum mismatch")
    if args.platform != "Windows":
        cask = (args.output / "homebrew/Casks/fluxdo.rb").read_text()
        for architecture in MACOS:
            if hashes[f"fluxdo-macos-{architecture}.dmg"] not in cask:
                raise ValueError("Cask archive checksum mismatch")
    if args.platform != "macOS":
        check_winget(args.output / "winget", hashes)
    print("Fixture manifests passed. These files are only for CI validation.")


def check_winget(directory, hashes):
    import jsonschema
    import yaml

    for path in directory.rglob("*.yaml"):
        text = path.read_text()
        schema_url = text.splitlines()[0].split("$schema=", 1)[1]
        # 官方短链和重定向目标偶有 503。仅重试下载，清单校验失败直接报错。
        schema = json.loads(subprocess.check_output([
            "curl", "-fsSL", "--proto", "=https", "--retry", "3", "--max-time", "30", "--", schema_url,
        ]))
        manifest = yaml.safe_load(text)
        jsonschema.validate(manifest, schema)
        if manifest["PackageVersion"] != "1.0.0":
            raise ValueError("Unexpected package version")
        if manifest["ManifestType"] == "defaultLocale":
            policy = Path(__file__).resolve().parents[2] / "PRIVACY.md"
            if not policy.is_file() or manifest.get("PrivacyUrl") != f"{REPOSITORY}/blob/main/{policy.name}":
                raise ValueError("WinGet 默认语言清单必须指向主分支的 FluxDO 隐私政策")
        if manifest["ManifestType"] == "installer":
            installer = manifest["Installers"][0]
            if installer["InstallerSha256"] != hashes["fluxdo-windows-x86_64-setup.exe"].upper():
                raise ValueError("WinGet installer checksum mismatch")
        print(f"Validated {path.name}")


if __name__ == "__main__":
    main()
