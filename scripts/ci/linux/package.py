"""把一份 Flutter Linux Release 目录打包为 deb 和 rpm。"""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from scripts.ci.release import LINUX_ASSET, Version


ROOT = Path(__file__).resolve().parents[3]
APP_ID = "com.github.lingyan000.fluxdo"


def package_version(tag):
    version = Version.from_tag(tag)
    if version is None:
        raise ValueError(f"无效的发布标签 {tag}")
    # 两个包管理器都将 ~ 排在正式版之前，数字段按数值比较。
    core = version.core_version
    pre = ".".join(version.prerelease).replace("-", ".")
    return f"{core}~{pre}" if pre else core


def output(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def stage_bundle(bundle, root):
    app = root / "usr/lib/fluxdo"
    # 桌面文件安装到系统目录。ffmpeg 由发行版维护，沿用应用的 PATH 查找。
    shutil.copytree(
        bundle, app,
        ignore=lambda path, _: {"share", "ffmpeg"} if Path(path) == bundle else set(),
    )
    for path in ("fluxdo", "libexec/fluxdo-webview", "lib/libapp.so",
                 "lib/libflutter_linux_gtk.so", "native/libfluxdo_core.so", "data/icudtl.dat"):
        if not (app / path).is_file():
            raise ValueError(f"Linux 构建缺少 {path}")

    binaries = []
    for path in app.rglob("*"):
        if not path.is_file():
            continue
        with path.open("rb") as stream:
            if stream.read(4) != b"\x7fELF":
                continue
        binaries.append(path)
        # 兼容第三方预编译库和旧构建目录，不能把构建机的临时路径带入安装包。
        rpath = output("patchelf", "--print-rpath", path)
        if rpath and any(not entry.startswith("$ORIGIN") for entry in rpath.split(":")):
            relative = os.path.relpath(app / "lib", path.parent)
            origin = "$ORIGIN" if relative == "." else f"$ORIGIN/{relative}"
            subprocess.run(["patchelf", "--set-rpath", origin, path], check=True)

    share = root / "usr/share"
    assets = ROOT / "flatpak"
    for src, directory in (
        (assets / f"{APP_ID}.desktop", "applications"),
        (assets / "icons" / f"{APP_ID}.png", "icons/hicolor/512x512/apps"),
        (ROOT / "linux/runner" / f"{APP_ID}.xml", "mime/packages"),
        (assets / f"{APP_ID}.metainfo.xml", "metainfo"),
    ):
        (share / directory).mkdir(parents=True, exist_ok=True)
        target = share / directory / src.name
        if src.suffix == ".desktop":
            # 从 Windows 检出的桌面文件也必须使用 LF。
            target.write_text(src.read_text(encoding="utf-8"), encoding="utf-8")
        else:
            shutil.copyfile(src, target)
    (share / "doc/fluxdo").mkdir(parents=True)
    shutil.copyfile(ROOT / "LICENSE", share / "doc/fluxdo/copyright")
    (root / "usr/bin").mkdir()
    (root / "usr/bin/fluxdo").symlink_to("../lib/fluxdo/fluxdo")
    subprocess.run(["chmod", "-R", "u=rwX,go=rX", root], check=True)
    subprocess.run(["desktop-file-validate", share / f"applications/{APP_ID}.desktop"], check=True)
    subprocess.run(["bash", ROOT / "scripts/ci/linux/check_bundle.sh", app], check=True)
    return binaries


def build_deb(root, binaries, version, dest):
    work = root.parent.parent
    (root / "DEBIAN").mkdir()
    (root / "DEBIAN").chmod(0o755)
    (work / "debian/control").write_text("Source: fluxdo\n\nPackage: fluxdo\nArchitecture: any\n")
    # 还要扫描独立进程和运行时动态加载的库，单独检查主程序会漏掉 WebKitGTK。
    deps = output(
        "dpkg-shlibdeps", "-O", f"-l{root}/usr/lib/fluxdo/lib", "-xfluxdo",
        *sorted(binaries), cwd=work,
    ).removeprefix("shlibs:Depends=")
    control = f"""Package: fluxdo
Version: {version}-1
Architecture: amd64
Section: net
Priority: optional
Maintainer: FluxDO <Lingyan000@users.noreply.github.com>
Homepage: https://github.com/Lingyan000/fluxdo
Installed-Size: {output("du", "-sk", root / "usr").split()[0]}
Depends: {deps}, ffmpeg, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good, gstreamer1.0-libav
Suggests: gnome-keyring
Description: Desktop client for the Linux.do community
"""
    (root / "DEBIAN/control").write_text(control)
    subprocess.run(["dpkg-deb", "--root-owner-group", "-Zxz", "--build", root, dest], check=True)


def build_rpm(root, binaries, version, dest):
    top = root.parent.parent / "rpm"
    # 仅过滤随包提供的私有库，其余 SONAME 和符号版本由 rpmbuild 自动计算。
    private = sorted(re.escape(path.name) for path in binaries if ".so" in path.name)
    subprocess.run([
        "rpmbuild", "-bb", ROOT / "linux/packaging/fluxdo.spec",
        "--define", f"_topdir {top}",
        "--define", f"app_version {version}",
        "--define", f"app_files {root}/usr",
        "--define", f"__requires_exclude ^({'|'.join(private)})[(]",
    ], check=True)
    rpm, = (top / "RPMS/x86_64").glob("*.rpm")
    shutil.copyfile(rpm, dest)


def package(bundle, directory, tag):
    version = package_version(tag)
    if output("dpkg", "--print-architecture") != "amd64":
        raise ValueError("Linux 发布构建需要 amd64 主机")
    with tempfile.TemporaryDirectory(prefix="fluxdo-") as temp:
        root = Path(temp) / "debian/fluxdo"
        binaries = stage_bundle(bundle.resolve(), root)
        deb = Path(temp) / f"{LINUX_ASSET}.deb"
        rpm = Path(temp) / f"{LINUX_ASSET}.rpm"
        build_deb(root, binaries, version, deb)
        build_rpm(root, binaries, version, rpm)
        directory.mkdir(parents=True, exist_ok=True)
        for artifact in (deb, rpm):
            shutil.move(artifact, directory / artifact.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--bundle", type=Path, default=Path("build/linux/x64/release/bundle"))
    parser.add_argument("--output", type=Path, default=Path(".artifacts/linux"))
    args = parser.parse_args()
    package(args.bundle, args.output, args.tag)
