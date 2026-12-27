"""用最小的本地二进制验证打包、动态依赖和 Arch 重打包，不下载应用。"""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

from scripts.ci.linux.package import APP_ID, ROOT, output, package, package_version
from scripts.ci.release import LINUX_ASSET, installers


def build_fixture(bundle):
    def compile_file(path, source, *flags):
        target = bundle / path
        target.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            ["cc", "-x", "c", "-", *flags, "-o", target], input=source, text=True, check=True,
        )

    # 保留主进程、WebKit 子进程和动态加载的原生库三条独立依赖链。
    compile_file("lib/libflutter_linux_gtk.so", "int flutter(void) { return 3; }", "-shared", "-fPIC")
    compile_file(
        "fluxdo",
        "extern int gtk_get_major_version(void), flutter(void);"
        "int main(void) { return gtk_get_major_version() != flutter(); }",
        "-Wl,--no-as-needed,-lgcc_s", f"-L{bundle}/lib", "-lflutter_linux_gtk",
        "-l:libgtk-3.so.0", f"-Wl,-rpath,{bundle}/lib",
    )
    compile_file(
        "libexec/fluxdo-webview",
        "extern int gtk_get_major_version(void), webkit_get_major_version(void);"
        "int main(void) { return gtk_get_major_version() != 4 || !webkit_get_major_version(); }",
        "-l:libgtk-4.so.1", "-l:libwebkitgtk-6.0.so.4",
    )
    compile_file(
        "native/libfluxdo_core.so",
        "extern unsigned long mpv_client_api_version(void);"
        "unsigned long version(void) { return mpv_client_api_version(); }",
        "-shared", "-fPIC", "-l:libmpv.so.2",
    )
    shutil.copyfile(bundle / "lib/libflutter_linux_gtk.so", bundle / "lib/libapp.so")
    (bundle / "data").mkdir()
    (bundle / "data/icudtl.dat").touch()
    (bundle / "ffmpeg").touch()


class LinuxPackageTest(unittest.TestCase):
    def test_reject_mixed_runtime(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory)
            build_fixture(bundle)
            helper = bundle / "libexec/fluxdo-webview"
            check = ["bash", ROOT / "scripts/ci/linux/check_bundle.sh", bundle, "--webview-only"]
            subprocess.run(["patchelf", "--add-needed", "libgtk-3.so.0", helper], check=True)
            mixed = subprocess.run(check, capture_output=True, text=True)
            self.assertNotEqual(mixed.returncode, 0)
            self.assertIn("Expected WebKitGTK", mixed.stderr)
            subprocess.run(["patchelf", "--remove-needed", "libgtk-3.so.0", helper], check=True)
            subprocess.run(["patchelf", "--remove-needed", "libgcc_s.so.1", bundle / "fluxdo"], check=True)
            unwind = subprocess.run(check, capture_output=True, text=True)
            self.assertNotEqual(unwind.returncode, 0)
            self.assertIn("libgcc_s before Flutter", unwind.stderr)

    def test_upgrade_from_beta(self):
        versions = [package_version(f"v1.2.3{suffix}") for suffix in ("-beta.2", "-beta.10", "")]
        self.assertEqual(versions, ["1.2.3~beta.2", "1.2.3~beta.10", "1.2.3"])
        for a, b in zip(versions, versions[1:]):
            subprocess.run(["dpkg", "--compare-versions", a, "lt", b], check=True)
            self.assertEqual(output("rpm", "--eval", f'%{{lua:print(rpm.vercmp("{a}", "{b}"))}}'), "-1")
        with self.assertRaises(ValueError):
            package_version("dev")

    def test_packages(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        work = Path(temp.name)
        bundle = work / "bundle"
        build_fixture(bundle)
        dist = work / "dist"
        package(bundle, dist, "v1.2.3")
        deb, rpm = dist / f"{LINUX_ASSET}.deb", dist / f"{LINUX_ASSET}.rpm"
        self.assertEqual(output("dpkg-deb", "-f", deb, "Version"), "1.2.3-1")
        self.assertEqual(output("rpm", "-qp", "--qf", "%{VERSION}-%{RELEASE}", rpm), "1.2.3-1")
        for deps in (output("dpkg-deb", "-f", deb, "Depends"), output("rpm", "-qpR", rpm)):
            for name in ("webkitgtk", "libmpv", "ffmpeg"):
                self.assertIn(name, deps)
            self.assertNotIn("libflutter_linux_gtk", deps)

        unpacked = work / "with spaces"
        subprocess.run(["dpkg-deb", "-x", deb, unpacked], check=True)
        usr = unpacked / "usr"
        self.assertFalse((usr / "lib/fluxdo/ffmpeg").exists())
        self.assertTrue((usr / f"share/applications/{APP_ID}.desktop").is_file())
        self.assertEqual(output("patchelf", "--print-rpath", usr / "bin/fluxdo"), "$ORIGIN/lib")
        subprocess.run([usr / "bin/fluxdo"], check=True)
        subprocess.run([usr / "lib/fluxdo/libexec/fluxdo-webview"], check=True)

        for name in installers() - {deb.name, rpm.name}:
            (dist / name).write_bytes(name.encode())
        subprocess.run([
            sys.executable, ROOT / "scripts/ci/generate_distribution_manifests.py",
            "--version", "1.2.3", "--assets", dist, "--aur-srcinfo",
        ], check=True)
        with zipfile.ZipFile(dist / "fluxdo-package-managers.zip") as archive:
            archive.extractall(work)
        aur = work / "aur/fluxdo-bin"
        self.assertIn("pkgver = 1.2.3", (aur / ".SRCINFO").read_text())
        shutil.copyfile(deb, aur / "fluxdo-1.2.3-x86_64.deb")
        subprocess.run(["makepkg", "--nodeps"], cwd=aur, check=True)
        arch, = aur.glob("*.pkg.tar.*")
        for archive in (rpm, arch):
            target = work / archive.name
            target.mkdir()
            subprocess.run(["bsdtar", "-xf", archive, "-C", target], check=True)
            subprocess.run(["diff", "-qr", "--no-dereference", usr, target / "usr"], check=True)
