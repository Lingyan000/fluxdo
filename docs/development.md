# 开发环境与日常命令

## 分层约定

- `mise`：统一工具链版本管理（Flutter、Rust、JDK）与本地开发任务入口
- `melos`：仅用于 workspace bootstrap
- `tool/*.dart`：真实脚本实现（`tool/cli.dart` 为单进程总入口，原脚本文件保留独立兼容给 CI / IDE）

## 快速开始

1. 安装 `mise`：

   - macOS：`brew install mise`
   - Windows：`winget install jdx.mise`（或 `scoop install mise`）
   - Linux：`curl https://mise.run | sh`（Arch：`sudo pacman -S mise`）

   按 `mise` 提示把 shell 激活脚本加入配置（例如 zsh：`eval "$(mise activate zsh)"`），可选启用补全：`mise completion zsh`。

2. 安装项目工具链（Flutter 3.50.3、Rust 1.96.0、JDK 21）并自动生成 IDE SDK 链接：

   ```bash
   mise install
   ```

   `postinstall` hook 会自动把当前激活的 Flutter SDK 链接到 `.tooling/flutter_sdk`（macOS/Linux 用符号链接，Windows 用无需管理员权限的 Junction）。

3. 一键初始化工作区（拉取 `fluxdo_render` 子模块、同步 SDK 链接、`melos bootstrap`、生成 l10n 与证书）：

   ```bash
   mise init
   ```

4. 运行应用：

   ```bash
   mise dev windows
   mise dev macos
   mise dev linux
   mise dev android --profile
   mise dev -- --dart-define=cronetHttpNoPlay=true
   ```

如果你不想通过 `mise` 任务运行，也可以直接调用 Dart 入口：

```bash
dart tool/cli.dart sync
dart tool/cli.dart dev macos
```

## Flux UI Gallery

用[独立入口](../tool/flux_ui_gallery/main.dart)检查[组件规范](component-guidelines.md)。在 VS Code 选择 `Flux UI Gallery` 或 `Flux UI Gallery (profile mode)`，也可在仓库根目录运行以下命令。

```sh
mise dev windows --target=tool/flux_ui_gallery/main.dart
mise dev windows --profile --target=tool/flux_ui_gallery/main.dart
```

将 `windows` 换成目标平台或用 `-d` 指定设备。Gallery 复用项目的原生宿主，安装到手机时沿用应用标识。示例值只保存在内存中。窄窗的目录与预览设置分别从两侧展开。

在「设计对比」里选择桌面预设，左侧保留现版，右侧可切换方案。默认的标准组只改变底部操作，按住重置或保存可检查相邻按钮的反馈。窄窗用顶部选项切换现版和其他方案。支持预览的行距组可以横拖、悬停或用方向键试读，移出或按 Esc 取消，松手或按回车确认。临时行距只显示在当前面板，确认后各面板同步。这里的保存只记录预览值，不写入阅读器偏好。

在「摘录卡片」里同时打开粗体和斜体，改变预览宽度或切换键鼠、混合输入，检查底部工具栏里的操作如何移入「更多」。点「保存」后更改格式，再用旁边的箭头还原或保存并预览。保存的样式仅在当前示例中有效。

手机、平板和桌面预设分别使用 390 × 844、800 × 1100 和 1200 × 800 的逻辑视口。旋转按钮交换宽高，百分比按钮切换原尺寸和适应画布。平台、输入方式和交互密度可分别覆盖，切换预设会保留手动选择，选「自动」恢复联动。平台模拟只影响预览中的组件策略，系统窗口和原生能力仍由运行设备提供。

在「输入与选择」里输入关键词、勾选「只搜标题」并展开排序菜单。方向键移动轮廓，回车才更新勾选，Esc 只关闭菜单。切换设备或缩放画布后应保留输入和选择，重置预览才清空。切到「进度指示器」可用同一个比例对照加载图案、进度环和进度条，切换未知进度后再检查减少动态效果。

在「自适应布局」中选择手机预设，再将平台切到 Windows，可在同一宽度下检查锚点菜单和键鼠热区。将输入改成「触控和键鼠」后，锚点入口保留，自动密度恢复触控尺寸。使用「预览弹层」检查落点和退出焦点。需要验证真实设备热插拔、系统返回和触觉反馈时，使用应用宿主。

慢放作用于 Gallery 整个窗口，刚度和阻尼只影响弹簧示例。曲线显示从静止出发的第一秒，重播按钮可在运动中反向。性能栏按秒统计整窗渲染帧数和两个阶段的 P95 耗时，空闲时显示短横线。调试模式另计预览区的组件重建次数。测量[性能预算](component-guidelines.md#性能预算)时恢复正常速度，在真实设备上使用 profile 模式。

## Flutter SDK、工具链与 UI 包

项目通过根目录的 [mise.toml](../mise.toml) 统一固定 Flutter 3.50.3（Dart 3.14）、Rust 1.96.0 和 Android Gradle JDK（Temurin 21）。

- 切换分支或升级版本后，执行 `mise install` 即可同步全部工具链并自动更新 `.tooling/flutter_sdk`；如需手动刷新链接，可执行 `mise r sdk:link`。
- VS Code 通过 `.vscode/settings.json` 直接指向 `.tooling/flutter_sdk`，无需个人配置；推荐安装 `.vscode/extensions.json` 中的 `mise-vscode` 扩展获得任务面板与 `mise.toml` 补全。
- Android Studio / IntelliJ 只需在 `Settings -> Languages & Frameworks -> Flutter` 中将 Flutter SDK path 指向 `<repo>/.tooling/flutter_sdk` 一次，后续版本升级与切分支都会自动跟随。

### Flutter 框架补丁

首次使用已有 SDK 时执行 `mise r sdk:link`。安装、同步和构建流程也会自动应用[已登记的 Flutter 补丁](../tool/flutter_sdk_patch.dart)。脚本会修改当前 SDK 的框架源码，共用该安装的项目也会读到这些文件。需要隔离时，将 `FLUXDO_FLUTTER_HOME` 指向项目专用的同版本 SDK，再执行 `mise r sdk:link`。

- [横滑识别](../tool/flutter_patches/horizontal_drag.patch)让分页和表格能把[方向识别器](../packages/flux_ui/lib/src/directional_horizontal_drag.dart)交给原生 `Scrollable`，避免外层再抢一次手势。升级时检查 `RawGestureDetector` 的无障碍横滑操作能否找到同一个识别器。表格只复用方向判定，保留连续滚动的惯性和回弹。
- [无障碍语义更新](../tool/flutter_patches/semantics_action_blocking.patch)只在 Android 论坛书签和话题正文[标记的子树](../lib/utils/scroll_semantics.dart)内生效。滚动开始或结束时，框架可能暂时禁用或恢复点击等操作。仅当平台收到的内容和可用操作都不变时才省去重复通知，内部状态和回调照常更新。升级时核对 `SemanticsNode.updateWith`、合并节点和新传给平台的字段，确保读屏服务能收到所有实际变化。
- [列表拖动](../tool/flutter_patches/scroll_view_drag.patch)在手势胜出后调用[应用滚动策略](../lib/utils/app_scroll_behavior.dart)。普通 `ScrollView` 和 `SingleChildScrollView` 保留自己的控制器和滚动物理。升级时检查松手速度经方向和动量修正后只判定一次，嵌套列表的内外层仍各自驱动惯性动画。局部需要调整滚动条或物理时，使用 `ScrollConfiguration.of(context).copyWith(...)` 继承应用策略。分页、编辑器、滚轮和自带拖动位置的可拖拽弹层保留原交互。

Android 列表纵向触摸默认启用慢拖平滑、中速衔接和快甩衔接。慢拖最多把已收到的 1 个逻辑像素留到下一帧，松手前结清。惯性衔接只在最后一次位移已画出且松手时满足速度、方向和边界条件时生效。构建时传入 `--dart-define=FLUXDO_ANDROID_DRAG_PACING=false` 可关闭慢拖平滑和中速衔接，快甩衔接仍然生效。框架已经开启触摸重采样时跳过这些处理。

### 升级 Flutter

1. 在独立、干净的目标 SDK 上对照上游改动。若上游已提供等价能力，先迁移应用和公共包中的调用，再移除对应补丁和登记项。关闭慢拖开关仍需框架接口。
2. 在目标 SDK 根目录按[登记顺序](../tool/flutter_sdk_patch.dart)逐份执行 `git apply --check <补丁路径>`，每份检查通过后用 `git apply <补丁路径>` 应用。横滑和列表拖动都修改 `scrollable.dart`，解决冲突时每份只保留自己的差异。确认接入点后，同步更新 `mise.toml` 和各补丁首行的 `base-commit`。脚本按完整提交号校验，即使只更新 Flutter 的修订号也要同步。
3. 执行 `mise r sdk:link`，再用 `dart tool/sync_ide_sdk.dart --check` 只读检查 SDK 链接、基准提交和补丁能否反向应用。行为兼容性还需验证横滑、无障碍操作和两种构建下的纵向拖动。

```bash
mise test test/tool/flutter_sdk_patch_test.dart test/tool/semantics_action_blocking_test.dart
mise test test/widgets/common/directional_paging_test.dart test/widgets/post/table_directional_scroll_test.dart test/pages/topic_detail_page/topic_timeline_track_test.dart test/widgets/common/fullscreen_swipe_back_test.dart
mise test test/widgets/common/app_scroll_behavior_test.dart test/utils/paced_scroll_drag_test.dart test/utils/fling_handoff_test.dart
mise test -- --dart-define=FLUXDO_ANDROID_DRAG_PACING=false test/widgets/common/app_scroll_behavior_test.dart test/utils/paced_scroll_drag_test.dart test/utils/fling_handoff_test.dart
```

Android 还需单独检查应用侧的 [HCPP 帧调度](../android/app/src/main/kotlin/com/github/lingyan000/fluxdo/HcppFramePacer.kt)，它不经过 SDK 补丁脚本。纯 Flutter 帧可随屏幕刷新独立提交，涉及平台视图的帧要和窗口同步。[FlutterJNI 适配层](../android/app/src/main/kotlin/com/github/lingyan000/fluxdo/HcppOverlayWorkaroundFlutterJNI.kt)检测到上游引入的 [`sealFrameTransactions`](https://github.com/flutter/flutter/commit/6597889f57b4922b95b3917967f8530fcbdd9515) 时会停用自定义调度。

浮层显隐仍由适配层处理。新引擎在光栅线程先封存本帧事务，平台线程还可能延后消费，因此不能根据 `endFrame2` 返回就推断事务已用完。升级时核对浮层显隐事务归属哪一帧、何时可以释放，并在 Android 14 及以上验证纯列表快甩、WebView 进出屏幕和页面销毁。

### 第三方包与平台构建

需要给少量第三方 pub 包补充最小修复或扩展钩子时，仓库维护标准补丁文件在 `tool/package_patches/*.patch`，而不是整包复制进仓库。`mise init`、`mise r sync`、`mise dev`、`mise build`、`mise test` 会在 `pub get` 前自动运行 `dart tool/package_patch.dart`，从本地 `PUB_CACHE` 拷贝对应版本的原包到 `.tooling/patched_packages/<包名>`（已被 `.gitignore` 忽略，不修改全局 `PUB_CACHE`）并应用补丁；若直接运行 `flutter pub get` 报路径不存在，先执行一次 `mise r patches` 或 `dart tool/package_patch.dart` 即可。完整原理、新增补丁与升级上游版本步骤见 [第三方包补丁说明](../tool/package_patches/README.md)。

应用和工作区组件使用 Flutter Widgets。[Flux UI](component-guidelines.md) 负责基础控件和主题，`common_ui` 提供窗口、路由、本地化及宿主交互。主窗口和小程序启动窗口通过 `AppThemeBridge` 接入正文与编辑器的主题和控件。
独立的 `devtools_extension` 使用 `devtools_extensions` 自带的界面环境。

Android 构建链与 Flutter 3.50 模板对齐：Gradle 9.5.0、AGP 9.3.1、Kotlin 2.4.20，Java/JVM 目标仍为 17。
首次构建请在 SDK Manager 安装 Android SDK Platform 37，通知插件所用的 AndroidX 库要求至少用 API 37 编译。
部分第三方插件仍使用旧 Kotlin 插件与 AGP DSL，因此保留 `android.builtInKotlin=false` 和
`android.newDsl=false`；待这些插件迁移后再统一启用内置 Kotlin。Android 库按实际 Kotlin 源码补齐旧编译插件，
编译 SDK 不低于宿主；这些处理不改变应用的 minSdk/targetSdk。旧 CargoKit 的 `Project.exec` 调用
由 `android/gradle/legacy-process.gradle` 转到 Gradle 的 `ExecOperations`，不改 pub 缓存。
Apple 继续使用 CocoaPods；未启用 HCPP。

## 常用命令

执行 `mise tasks` 查看完整任务列表，或直接执行 `mise run`（简写 `mise r`）进入模糊搜索交互选择。不与 `mise` 内置命令重名的任务可直接 `mise <任务>` 调用（`sync`、`doctor` 与内置命令同名，用 `mise r sync` / `mise r doctor`）：

- `mise init`：首次克隆或新建 git worktree 一键初始化（子模块 + SDK 链接 + bootstrap + sync）
- `mise bootstrap`：初始化 workspace 依赖和包链接（`melos bootstrap`）
- `mise r sync`：显式同步第三方包补丁、依赖、增量 l10n 生成物、代理证书资源与 IDE SDK 链接
- `mise sdk:link` 同步 Flutter SDK 补丁，并把当前激活的 Flutter SDK 链接到 `.tooling/flutter_sdk`
- `mise r patches` / `mise r patches:check`：准备或校验 `tool/package_patches/*.patch` 对应的本地补丁包
- `mise l10n`：生成国际化代码（带增量指纹缓存；加 `-- --force` 强制重跑）
- `mise l10n:check`：严格检查国际化生成物是否最新
- `mise splash-motion` / `mise splash-motion:check`：生成或校验启动 logo 描线动画
- `mise clean`：执行 `flutter clean` 并重置依赖与 l10n 缓存指纹
- `mise rebuild <flutter build args...>`：先清理，再执行 `flutter build`
- `mise dev [macos|windows|linux|ios|android|chrome] [flutter run args...]`：运行应用（支持直接写平台简写；`mise r run` / `mise r r` 为别名）
- `mise build <target> [flutter build args...]`：执行 `flutter build`（别名 `mise r b`）
- `mise test [flutter test args...]`：执行工作区测试（别名 `mise r t`）
- `mise test:arch`：运行全部架构守卫测试（提交前必跑）
- `mise drive [flutter drive args...]`：执行 `flutter drive`
- `mise native [args...]`：显式准备原生产物
- `mise r doctor`：检查 `mise` / Flutter / Dart / Cargo / JDK、SDK 链接、l10n、证书和 Android 本地签名状态（别名 `mise r d`）
- `mise analyze [args...]`：执行 `flutter analyze`（别名 `mise r a`）
- `mise net:check [dart|rust|python]`：运行网络回归检查
- `mise render:golden`：运行 `packages/fluxdo_render` 全量 golden 测试
- `mise release:check`：执行发版前检查
- `mise release`：交互式发版向导（支持选稳定版 / 预发布）
- `mise prerelease`：预发布发版向导
- `mise ipa`：构建无签名 iOS IPA

当透传参数与 `mise` 自身的短参数冲突（如 `-f`、`-j`）时，可用 `--` 分隔：

```bash
mise dev macos --release
mise release patch --dry-run
mise l10n -- --force
```

## 自动行为

- `mise dev` / `mise build` / `mise drive` 会以单进程自动执行项目预处理（带依赖与 l10n 增量跳过），并在能识别目标平台时自动执行对应的 `native:prepare`
- `mise test` 会自动执行测试所需的 `pub get + 增量 l10n`
- `mise release` / `mise prerelease` 会在真正写入版本号和打 tag 前自动执行发版前检查
- `mise r sync` 不是 hook，而是手动的显式预热命令；日常直接 `mise dev` / `mise build` 即可
- 插件界面的 rfw 核心组件包含动态图标解码，统一入口仅对 `flutter build` 的 profile/release 默认传入 `--no-tree-shake-icons`。直接调用 `flutter build` 时需要自行传入该选项，命令行显式指定的裁剪选项会保留。`flutter run` / `drive` 不接受该选项，也不启用图标裁剪。

## 国际化工作流

- 协作源文件只保留 `lib/l10n/modules/**` 下的模块化 ARB
- `lib/l10n/slang/`、`lib/l10n/generated/app_localizations_compat.g.dart` 和 `packages/common_ui/lib/src/control_labels.g.dart` 由 `mise l10n` 生成，不提交 Git
- 通用控件复用 `common` 模块里标记为 `control` 的文案。在单独运行 `common_ui` 测试前，先在仓库根目录执行一次 `mise r sync`
- 修改 ARB 后，执行 `mise r sync` 或 `mise r l10n`
- 日常运行/构建入口会自动处理 l10n，未改动 ARB 时自动命中增量缓存跳过

## IDE 集成

- Android Studio / IntelliJ 的共享运行配置提交在 [`.run/`](../.run/)，不放进被忽略的 `.idea/`
- `FluxDO` 运行配置的 before-launch 只保留一个 `Run Prepare`
- 这个 before-launch 会串行执行 `app:prepare` 和 `native:prepare auto`，避免 IDE 按多个步骤反复弹终端
- VS Code 的 [launch.json](../.vscode/launch.json) 和 [tasks.json](../.vscode/tasks.json) 也已切到同一套预处理链路

## 平台约定

- Android 只有在 `android/key.properties` 和 keystore 都完整可用时才使用本地签名
- 当本地签名材料完整时，`debug/profile/release` 都会使用本地签名
- 当本地签名材料缺失时，`debug` 使用默认 debug signing，`profile/release` 自动回退到 debug signing
- Android 构建优先使用 `mise.toml` 托管的 JDK（`JAVA_HOME`）或 `FLUXDO_ANDROID_JAVA_HOME`，未配置时自动回退探测 Android Studio 自带 JBR
- Apple 平台不再把 `DEVELOPMENT_TEAM` 写死在共享 `pbxproj`
- 如需 Xcode 真机签名或本地签名构建，复制 [apple/Local.xcconfig.example](../apple/Local.xcconfig.example) 为 `apple/Local.xcconfig`，按文件内注释选择签名方案
- 原生产物准备统一走 `mise r native ...` 或 `dart tool/project_tasks.dart native:prepare ...`
- Windows / iOS 平台工程已移除内置 cargo / shell build hook，只消费仓库脚本预先落盘的 native 产物
- macOS 保留一个轻量级 bundle copy/sign 阶段，只负责拷贝和签名已准备好的 native 产物

## 网页视图

五个平台共用工作区插件 `packages/fluxdo_webview`。新增前台页面通过
`buildAppWebView` 创建，后台任务使用 `createBackgroundWebView`。
页面保活、关页和并发请求的约束见[网页会话与后台复用](shared-webview-runtime.md)。

Windows 需要在 PATH 中提供 `nuget.exe`，CMake 会在构建目录还原固定版本的
WebView2 SDK。运行时使用系统 WebView2。Android 使用系统 WebView，iOS 和
macOS 共用 `darwin` 下的 WKWebView 实现。

## Linux 桌面开发（Arch / Omarchy）

通过 `mise install` 安装 `mise.toml` 固定的 Flutter 3.50.3、Rust 1.96.0 与 JDK 21。

安装构建和运行依赖：

```bash
sudo pacman -S --needed base-devel clang cmake ninja pkgconf python git curl xz \
  gtk3 libx11 libxi libepoxy libsecret glib-networking wayland wpewebkit alsa-lib mpv \
  gst-plugins-base gst-plugins-good gst-libav mise
mise install
flutter doctor -v
mise dev linux
```

`flutter doctor` 的 Linux toolchain 应通过；只开发 Linux 桌面时不需要配置
Android SDK 或 Chrome。项目启动入口会自动准备依赖、国际化代码、证书和
`linux/runner/native/libfluxdo_core.so`，不要跳过原生库准备而直接运行 `flutter run`。

新版 Arch 的 `wpewebkit` 提供 WPEPlatform 和 headless 后端，已不再提供旧的
`libwpe` / `wpebackend-fdo` 包。CMake 检测到 `wpe_buffer_get_display` 时使用
WPEPlatform。旧接口中最后一帧与视图会互相持有，因此这类发行版需要安装
`libwpe` 和 `wpebackend-fdo`。音频依赖 GStreamer，视频依赖系统 `libmpv`，
仅安装 Flutter 工具链不足以运行完整应用。

在 Try Omarchy 中开发时，建议把 Windows 共享目录中的源码同步到 Linux
主目录再构建，并排除 `.dart_tool/`、`build/`、`.tooling/`、`.pub-cache/`、
`core/net_core/target/` 和各平台的原生产物。Windows 生成的路径、插件链接和
二进制不能直接用于 Linux；也不要让两个系统同时写同一套构建缓存。
通过 SSH 启动图形应用时，需要使用当前桌面会话的 `DISPLAY`、
`WAYLAND_DISPLAY`、`XDG_RUNTIME_DIR` 和 D-Bus 环境。

内存较小的虚拟机可减少首次 Rust 调试构建的资源消耗：

```bash
CARGO_BUILD_JOBS=3 CARGO_PROFILE_DEV_DEBUG=0 CARGO_INCREMENTAL=0 mise dev linux
```

验证 Linux WebView 的 SSL 回调与本地 HTTPS 加载（需要 `openssl` 和图形会话）：

```bash
flutter test test/services/webview/webview_bridge_test.dart
FLUXDO_LIVE=1 flutter test test/services/network/core/net_core_webview_trust_test.dart
dart tool/flutterw.dart run -d linux -t tool/linux_webview_smoke.dart
```

冒烟入口会创建临时自签名证书和仅监听回环地址的 HTTPS 服务，验证拒绝证书、
异步允许证书后的首次加载重试、DER 证书传递、JavaScript 和 Cookie 互通，
以及可见 `WebView` 的 HTTPS origin、保活页面卸载恢复、iframe 重定向与
消息交互、主页面离站拦截。
WPE 的导航动作只提供目标窗口名称，无法可靠区分主页面和无名 iframe；Linux
小程序使用 `onNavigationResponse` 的主框架标记处理离站，避免把 `frame-host`
当作外部链接。此检查在收到响应后、提交文档前执行。
它不会安装系统证书或使用论坛账号，结束时清理临时文件并退出；结果输出为
`FLUXDO_WEBVIEW_SMOKE` JSON，可用环境变量 `FLUXDO_SMOKE_REPORT` 指定报告路径。
完成后使用 `mise dev linux` 恢复正常应用入口。

Linux 的原生回收测试会在临时会话中加载本地 HTML，检查关页后上下文和网页
能否释放。WPEPlatform 还会等到首帧绘制，检查底层视图和显示设备的弱引用。
在已经配置过的 Linux 构建目录下执行，以下用 x64 调试构建举例。

```bash
cmake --build build/linux/x64/debug --target fluxdo_webview_lifetime_test
build/linux/x64/debug/plugins/fluxdo_webview/fluxdo_webview_lifetime_test
```

## macOS 代码签名

macOS 默认走 adhoc 签名（`AppInfo.xcconfig` 中 `FLUXDO_APPLE_CODE_SIGN_IDENTITY_MACOSX = -`），无需证书即可构建。但 adhoc 签名的 CDHash 每次构建都变，钥匙串（`flutter_secure_storage`）会把新构建当成新 app，每次启动反复弹「想要使用钥匙串中的 flutter_secure_storage_service」授权窗。

消除弹窗需要一个稳定的签名身份。无 Apple ID 时可用自签证书：

```bash
# 1. 生成 100 年期自签代码签名证书 + p12（目录自选，不要放进仓库）
openssl req -x509 -newkey rsa:2048 -keyout fluxdo-key.pem -out fluxdo-cert.pem \
  -days 36500 -nodes -subj "/CN=FluxDO Code Signing" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  -addext "basicConstraints=critical,CA:false"
openssl pkcs12 -export -legacy -out fluxdo-codesign.p12 \
  -inkey fluxdo-key.pem -in fluxdo-cert.pem -passout pass:<密码>

# 2. 导入 login 钥匙串并授信（codeSign 策略）
security import fluxdo-codesign.p12 -k ~/Library/Keychains/login.keychain-db \
  -P <密码> -T /usr/bin/codesign
security add-trusted-cert -p codeSign -r trustRoot \
  -k ~/Library/Keychains/login.keychain-db fluxdo-cert.pem

# 3. 确认 identity 有效
security find-identity -v -p codesigning   # 应列出 "FluxDO Code Signing"
```

然后在 `apple/Local.xcconfig` 中启用（见 example 文件的「用法 1」）。切换后首次启动钥匙串还会弹最后一次（旧 ACL 只认 adhoc 旧构建），点「始终允许」后 rebuild 不再弹。

CI 发版使用同一张证书：把 p12 的 base64 与密码配置为仓库 secrets `MACOS_CODESIGN_P12_BASE64` / `MACOS_CODESIGN_P12_PASSWORD`（见 `.github/workflows/build.yaml` 的 "Setup macOS code signing" 步骤）。secrets 缺失时（如 fork）自动回退 adhoc 签名，构建不会失败。自签证书不等于公证，用户下载 DMG 后仍需右键打开或 `xattr -cr` 解除隔离，与 adhoc 时代一致。


## 网络回归 CI

`network-regression.yaml` 在 PR、dev/main 推送时按改动路径选择检查；文档改动只经过选择和结果汇总。
同一 PR 的旧任务会被新提交取消，不启动 BrowserStack、不连接私有 Tailnet、不探测公网指纹服务。

本地复用同一入口（先完成 `mise r sync` 或 `dart tool/project_prep.dart test`）：

```sh
mise r net:check dart
mise r net:check rust
mise r net:check python
```

- Dart：网络专项测试、全部架构守卫、定向 analyze。范围在 `tool/ci/network_checks.json`，没有接入应用的存量全量失败。
- Rust：Linux 上运行全部 Core 库测试，使用本地套接字；0 项测试不能算成功。
- Python：严格证据比对、负对照、采样驱动清理和设备预算测试，不创建真实设备会话。
- 原生代码变化：追加对应 Core 编译检查；共享 Core 变化检查 Android arm64、Windows、macOS 和 iOS device/simulator。
  Apple Swift 身份代码以 iOS 15 部署目标检查。这些是 Core/SDK 编译检查，不是五平台完整应用构建或真机运行证据。
- 缓存依赖和 Rust 编译结果；冷缓存可能明显慢于本地或后续运行。`Network regression result` 是统一汇总状态，仓库规则可将其设为必需检查。

独立的 `native-bridge.yaml` 在涉及核心、桥接和网络设置的 PR 及 dev/main 推送中检查绑定，并复用 Linux 探针构建的 Debug 库执行 Flutter 真实核心回归。Android 和 iOS 宿主改动会追加对应模拟器的冒烟测试，共用宿主输入改动会追加两端。推送 `v*` 标签或手动运行会验证桌面三端的 Release 库和两个移动端宿主。本地可执行 `mise r bridge:test <桌面动态库路径>`，详见[桥接运行时验证](../tool/bridge/README.md#运行时验证)。

`network-diagnostics.yaml` 是唯一手动诊断入口，每次选择一个平台；默认 TCP，H3 必须显式选择。
Windows Flutter 选项固定运行生产 H3 探针及错误 SPKI 负对照。H3 未校准时严格诊断会失败，不表示 TLS/H2 不可用。
诊断使用一次性 GitHub runner/模拟器，不访问付费真机平台；产物保留 7 天。
完整应用仍沿用现有 `build.yaml` 发布构建，不在每次提交重复打包。

早期的临时诊断分支与工作流已归档在 `archive/fingerprint-diagnostics-20261116` 标签。
