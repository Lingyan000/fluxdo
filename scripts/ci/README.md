# CI 脚本目录

`scripts/ci/` 只保留 CI / 打包链路内部脚本，不作为日常开发入口。

## 发布与本地验证

日常开发使用 `mise`。发版边界、失败重试和安装验收见[发版说明](../../docs/release.md)。脚本均在仓库根目录执行。

- `release.py` 从标签生成版本信息和构建矩阵，发布检查使用同一份架构定义。项目工具版本由 `tool/ci/versions.mjs` 读取 `mise.toml`。
- 各平台目录的 `build.sh` 或 `build.ps1` 负责构建、检查原生导出和打包。独立的 `flatpak/` 负责联网准备与离线打包。
- `release_notes.sh` 供预览和正式发布共用。`publish_release.py` 会写入 GitHub，验证时使用模拟测试。
- `tool/ci/distribution_checks.mjs` 根据变更路径选择分发检查。新增入口时同步核对工作流触发路径和分流测试。

以下命令只做本地检查，分别需要 Python 3 和 Node.js 24。Linux 安装包测试还需要[打包依赖](../../docs/release.md#linux-原生包)。

```sh
python3 -m unittest discover -s scripts/ci
python3 -m unittest discover -s scripts/ci/linux
python3 -m unittest discover -s scripts/ci/flatpak
node --test tool/ci/*.test.mjs
```

## Android 插件兼容验证

`android/gradle/kotlin_compat.gradle` 在应用显式关闭 AGP 内置 Kotlin 时，
为含 Kotlin 源码的 Android library 提前应用 KGP。某些插件只检查 AGP
版本，Flutter 的静态检测又会把条件分支中的 `apply` 当成已应用，导致
插件类未编译、最终在 `GeneratedPluginRegistrant` 中报找不到类。
排查时除检查 Gradle 配置，还应执行对应插件的 `compileReleaseKotlin`
并确认 class 产物，再验证应用的 Release APK 构建。

`android/gradle/cargokit_compat.gradle` 为仍调用 `Project.exec` 的 Cargokit
插件转接到 Gradle 9 的 `ExecOperations`，仅作用于 Android 的 Cargokit 子项目。
安装 Flutter 依赖及 Gradle 9 后，可离线运行：

```sh
python3 scripts/ci/android/check_cargokit_compat.py --gradle "$PWD/android/gradlew"
```

检查直接加载当前依赖的真实 Cargokit 任务，覆盖原始错误、命令和环境变量、
带空格路径、非零退出以及其他插件隔离。上游全部迁移后应一并移除兼容层和此检查。

## Windows 自更新发布约定

- 发布资源保持 `fluxdo-windows-x86_64-setup.exe` 和同名 `.sha256`。现有 release job 已为所有产物生成校验文件；更新端优先校验 GitHub API 返回的 SHA-256 digest，没有 digest 时必须成功获取并校验 `.sha256`，不会在校验失败后执行安装包。
- Windows 构建 job 先运行 `test/services/windows_update_service_test.dart`，再构建应用和 `windows/setup.iss`。原生桥变更需要完整重编译 Windows，热重载无法更新原生代码。
- 新安装包识别 `/UPDATE=1 /UPDATEPID=... /UPDATEHWND=...`。在 `PrepareToInstall` 请求指定窗口正常关闭并等待进程退出，成功后以原用户身份重启；不通过进程名称强杀应用，不自动重启系统。目录和当前用户／所有用户范围从本机安装记录确定。
- 先手动安装包含更新器的版本，之后的新版本才能应用内更新。便携 ZIP 版和缺少校验资源的发布回退到发布页。
- 下载包位于系统临时目录的独立 `fluxdo-update-*` 子目录；取消或校验失败会清理。安装交接后保留安装包，安装器通过 `/LOG` 将日志写入用户临时目录，便于失败排查。

发布前用两个不同版本的安装包验证：当前用户安装、自定义含空格／中文的目录、所有用户安装与 UAC 取消、下载取消与重试、更新后版本号及登录状态、便携版回退。测试真实覆盖安装必须使用独立测试安装，不能用本地开发目录充当安装目录。
