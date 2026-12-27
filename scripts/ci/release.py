"""发布版本、目标架构与对外提供的文件。"""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import re


ANDROID = [
    {"arch": "arm64-v8a", "rust": "aarch64-linux-android", "flutter": "android-arm64"},
    {"arch": "armeabi-v7a", "rust": "armv7-linux-androideabi", "flutter": "android-arm"},
    {"arch": "x86_64", "rust": "x86_64-linux-android", "flutter": "android-x64"},
]
MACOS = ("arm64", "x86_64")
LINUX_ASSET = "fluxdo-linux-x86_64"
MANAGERS = "fluxdo-package-managers.zip"


TAG_PATTERN = re.compile(
    r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
    r"(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?"
    r"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?"
)


@dataclass(frozen=True)
class Version:
    core: tuple[int, int, int]
    prerelease: tuple[str, ...]

    @property
    def core_version(self):
        return ".".join(map(str, self.core))

    @property
    def precedence(self):
        identifiers = tuple(
            (0, int(part)) if part.isdigit() else (1, part)
            for part in self.prerelease
        )
        return (*self.core, not self.prerelease, identifiers)

    @classmethod
    def from_tag(cls, tag):
        match = TAG_PATTERN.fullmatch(tag)
        if match is None:
            return None
        prerelease = tuple(match[4].split(".")) if match[4] else ()
        if any(part.isdigit() and len(part) > 1 and part[0] == "0" for part in prerelease):
            return None
        return cls(tuple(int(match[index]) for index in (1, 2, 3)), prerelease)


def installers():
    return {
        *(f"fluxdo-{target['arch']}.apk" for target in ANDROID),
        *(f"fluxdo-macos-{arch}.dmg" for arch in MACOS),
        *(f"{LINUX_ASSET}.{ext}" for ext in ("deb", "rpm", "flatpak")),
        "fluxdo-unsigned.ipa",
        "fluxdo-windows-x86_64-setup.exe",
        "fluxdo-windows-x86_64.zip",
    }


def release_assets(version):
    names = installers() | {f"appcast-macos-{arch}.xml" for arch in MACOS}
    if not version.prerelease:
        names.add(MANAGERS)
    return names


def metadata(tag):
    version = Version.from_tag(tag)
    if version is None:
        raise ValueError(f"无法识别应用版本标签 {tag}")
    return {
        "version": tag[1:],
        "core_version": version.core_version,
        "channel": "prerelease" if version.prerelease else "stable",
        "android": {"include": ANDROID},
        "macos": {"include": [
            {"arch": arch, "exclude_arch": " ".join(other for other in MACOS if other != arch)}
            for arch in MACOS
        ]},
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True)
    for key, value in metadata(parser.parse_args().tag).items():
        print(f"{key}={value if isinstance(value, str) else json.dumps(value)}")
