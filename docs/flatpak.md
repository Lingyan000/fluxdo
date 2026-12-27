# Flatpak 打包

Flatpak 在 `org.gnome.Sdk` 内编译，使用同一分支的 `org.gnome.Platform` 运行。
直接使用发行版系统库的安装包见 [Linux 原生包](release.md#linux-原生包)。
Flutter 主窗口依赖 GTK 3，`libexec/fluxdo-webview` 依赖 GTK 4 和 WebKitGTK 6.0。
两者通过私有通道传递控制消息，网页画面通过嵌套 Wayland 合成器送入 Flutter 纹理。
宿主桌面可以使用 X11 或 Wayland。安装 Flatpak 的用户无需另外安装网页引擎。

## 构建和交付

[发布工作流](../.github/workflows/build.yaml) 将联网准备和离线构建分开。

1. `flatpak_prepare_sources` 执行 [prepare_source_tree.sh](../scripts/ci/flatpak/prepare_source_tree.sh)。
   按项目版本准备 Flutter SDK 和 Linux 引擎，应用包补丁，将项目、Pub 缓存、Rust 工具链、Cargo 依赖与第三方源码打入内部源码包。
   `.tooling/patched_packages` 和 `.flutter-plugins-dependencies` 必须一起保留，否则离线构建无法重建 Linux 插件链接。
2. `flatpak_package` 将源码包解到 `flatpak/stage/source-tree`，按 [manifest](../flatpak/com.github.lingyan000.fluxdo.yml) 构建。
   [build_app.sh](../scripts/ci/flatpak/build_app.sh) 重定位 Pub 元数据，重建插件相对链接，准备原生核心，通过 CMake 和 Ninja 生成并安装应用到 `/app/fluxdo`。
   安装检查要求网页进程拥有执行权限且能够解析共享库。
3. 用户运行 `/app/bin/fluxdo`。应用从自身可执行文件的位置查找 `libexec/fluxdo-webview`。
   WebKitGTK 的内容、网络进程和动态库由 GNOME 运行时提供，随运行时更新。更新运行时分支时，还需核对 CI 容器、LLVM 扩展、媒体编解码扩展以及 WebKitGTK 的子进程。

## 离线构建的约束

- 暂存 SDK 直接运行已准备的 Flutter 工具快照，避免构建期间重新解析网络依赖。修改 Flutter 版本后需要重新准备源码包。
- 源码包中的 Pub 元数据可能带有准备机器的绝对路径，先运行 `relocate_staged_pub_metadata.py`，再运行 `rebuild_linux_plugin_symlinks.py`。所有 Linux 插件目标必须位于暂存树内。
- Flutter 的原生构建钩子也在离线环境中执行。`sqlite3` 通过根目录 `pubspec.yaml` 指向[本地源码](../third_party/sqlite3/README.md)。需要外部归档的媒体和 OCR 依赖由 manifest 预先下载并校验。
- 音频依赖 GStreamer，视频播放另行编译 libmpv 及其依赖。GNOME 51 运行时管理 `codecs-extra` 扩展，媒体压缩另用清单提供的 `/app/bin/ffmpeg`。

## 本地验证

在已配置 Flutter、Rust 和 Docker 的 Linux 主机上运行以下命令。

```bash
python3 -m unittest discover -s scripts/ci/flatpak
bash scripts/ci/flatpak/run_local_package.sh
```

可用 `SKIP_PREPARE=1 bash scripts/ci/flatpak/run_local_package.sh` 复用已有的
`.artifacts/flatpak/fluxdo-flatpak-source-tree.tar.gz`。更改源码、SDK 或包补丁后需要重新生成该归档。

检查 SDK 的开发接口及已安装应用的实际依赖时，使用 manifest 指定的分支。

```bash
flatpak run --command=pkg-config org.gnome.Sdk//51 --modversion \
  gtk+-3.0 gtk4 webkitgtk-6.0 wayland-server wayland-protocols xkbcommon pixman-1
flatpak run --command=sh com.github.lingyan000.fluxdo -c \
  'test -x /app/fluxdo/libexec/fluxdo-webview && ldd /app/fluxdo/libexec/fluxdo-webview'
```

网页功能与原生回收检查见[Linux 桌面开发](development.md#linux-桌面开发arch--omarchy)。
