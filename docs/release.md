# 发版与 iOS IPA

## 版本亮点(stable 发版前)

stable 版本的发布日志正文取自 `highlights/v<版本>.md`(用户视角亮点),GitHub Release 会把全量
commit 明细折叠在 `<details>` 里,Telegram / AltStore 只发亮点。文件缺失时 CI 自动回退全量明细,
不挡发版,但 `release.dart` 会在发版信息里警告。

发版前在 Claude Code 里运行 `/release-highlights` 起草,人工修订后提交(tag 必须打在包含该文件的
commit 上),写作约定见 `highlights/README.md`。beta / rc 不需要亮点文件。

## 标准入口

本地开发推荐直接使用 `mise`：

```bash
mise r release
mise r release patch
mise r release minor
mise r prerelease
mise r prerelease next --preid beta
mise r prerelease patch --preid rc
mise r release 0.1.0
mise r prerelease 0.1.0-beta.0
mise r ipa
mise r ipa 0.2.3
```

支持直接附带 `--dry-run`、`--skip-analyze` 等参数，无需额外 `--`：

```bash
mise r release patch --dry-run
```

自动化、CI 或脚本化场景直接调用 Dart 入口：

```bash
dart tool/release.dart --track release
dart tool/release.dart --track release patch
dart tool/release.dart --track release minor
dart tool/release.dart --track prerelease
dart tool/release.dart --track prerelease next --preid beta
dart tool/release.dart --track prerelease patch --preid rc
dart tool/release.dart --track release 0.1.0
dart tool/release.dart --track prerelease 0.1.0-beta.0
dart tool/build_ipa_nosign.dart
dart tool/build_ipa_nosign.dart 0.2.3
```

## `release` 会做什么

- 稳定版通道使用 `patch/minor/major`
- 预发布通道使用 `patch/minor/major/next`
- 兼容模式下仍接受旧的 `prepatch/preminor/premajor/prerelease`
- 优先用最新 Git tag 作为版本计算基线；同核心版本时不会丢失预发布序列
- 启动时自动展示分支、基线版本、距上个 tag 的提交摘要与工作区状态
- 终端支持时使用基于 ANSI 相对光标的交互式 TUI；在 IDE / 无 TTY 场景下自动退回普通行输入
- 不传版本参数时进入交互式向导：可直接选通道、版本类型、预发布标识，并在汇总卡片下选择完整发版 / 跳过检查快速发版 / dry-run / 返回重选
- 校验版本号格式与通道匹配
- 检查当前目录是否为 Git 仓库、工作区是否干净、tag 是否已存在
- 执行发版前检查（`mise release:check` / `dart tool/project_tasks.dart release:prepare`：默认做生成物校验 + 自上个 tag 变更文件的增量 `analyze` + `test/architecture` 架构守卫；加 `--full-analyze` / `--full-test` 可跑全量）
- 更新 `pubspec.yaml` 版本号
- 创建 commit、tag，并推送到远端

## 使用约束

- 发版前请确保所有改动已提交或已暂存清理
- 默认建议在 `main` 分支执行；非 `main` 会在最终摘要中提示
- 本地人工发版使用 `mise r release`（可交互选择稳定版或预发布）
- 本地人工直达预发布使用 `mise r prerelease`
- 自动化或 CI 场景直接使用 `dart tool/release.dart ...`
- 预发布版本通过 `--preid` 指定 `beta` / `rc`
- 同一核心版本共用一个 GitHub Release。例如 `0.2.31-beta.1`、`0.2.31-beta.2` 和 `0.2.31` 依次更新同一条 Release 的完整标签、标题、说明和安装包。
- Release 标题保留完整版本号，例如 `FluxDO v0.2.31-beta.10`，关联标签为 `v0.2.31-beta.10`。Beta / RC 显示 `Pre-release` 标识，正式版发布时标题变为 `FluxDO v0.2.31` 并取消该标识。应用通过完整标签比较版本，开启「检查 Beta 更新」后可发现预发布。
- 发布流程按核心版本串行执行。较旧版本的构建晚完成时会跳过发布，产物上传失败时保留草稿，可重跑恢复。
- [发布工作流](../.github/workflows/build.yaml) 在修改现有 Release 前核对五个平台的安装包、两种 macOS 架构的更新文件和对应的 SHA-256 校验文件。正式版还会核对包管理器清单中的版本与安装包摘要。缺少文件、空文件或多出未声明的文件都会阻止发布。
- 上传后核对远端文件列表、大小和状态。GitHub 返回[产物摘要](https://docs.github.com/en/rest/releases/assets)时还会比对 SHA-256。替换后旧 Beta 下载链接失效，Git 标签保留用于源码追溯。客户端检查 Beta 更新时会重新验证服务器状态。
- 发布完成后，Telegram 通知、正式版 AltStore 源和主分支更新日志各自执行。某一项失败可在同一次 Actions 运行中单独重试该任务，无需重建安装包。跳过的旧版本不会触发这三项任务。
- iOS 无签名 IPA 只能在 macOS 上打包
- `ios:ipa-nosign` 不传版本号时，会默认读取 `pubspec.yaml` 当前版本并进入确认

## 常用示例

```bash
# 交互式向导（选择通道、版本、检查模式）
mise r release

# 日常修复发版
mise r release patch

# 跳过 analyze 和 test，直接进入版本提交/tag 流程
mise r release patch --skip-analyze --skip-test -y

# 新增功能发版
mise r release minor

# 开始一轮 beta
mise r prerelease patch --preid beta

# 继续 beta.1 -> beta.2
mise r prerelease next --preid beta

# 交互式输入 IPA 版本并确认构建
mise r ipa

# 跳过最终确认
mise r release patch -y

# 只预览，不真正写入和推送
mise r release minor --dry-run
```

如果你是在某些 IDE 终端或无 TTY 场景下执行，交互确认仍然异常，直接加 `-y` / `--yes` 即可。

## 相关命令

```bash
mise r release:check
dart tool/project_tasks.dart release:prepare
dart tool/project_tasks.dart native:prepare ios --release
dart tool/flutterw.dart build ios --release --no-codesign
```

## macOS Sparkle 自更新

macOS Release 构建通过 Sparkle 2.10.1 完成下载、签名校验、安装和重启。应用内的更新检查设置、
发布说明和“立即更新”入口沿用现有 Flutter 流程，确认后进入 Sparkle 的原生更新界面。
Debug 构建点击更新会打开发布页。

- Sparkle 依赖通过 Swift Package Manager 锁定，原生桥位于 `macos/Runner/MacOSUpdateHandler.swift`。
- 应用按选中的版本和当前进程架构获取 appcast，Rosetta 进程使用 x86_64 更新包。
- 更新源与 DMG 下载接入 GitHub 反代设置。原生请求受 macOS App Transport Security 约束，反代使用 HTTPS。
- 首次安装包含 Sparkle 的版本后，后续版本才能通过应用内更新安装。

### 更新签名

公钥保存在 `macos/Runner/Info.plist` 的 `SUPublicEDKey`，私钥保存在 macOS 钥匙串的
Sparkle 条目中，账户名为 `com.github.lingyan000.fluxdo`。发布仓库的 GitHub Actions Secret
使用 `SPARKLE_PRIVATE_KEY`。私钥长期保留，常规发版复用现有密钥。

正式版和预发布构建在 DMG 打包完成后运行 `scripts/ci/macos/generate_appcast.py`。脚本校验 tag 的核心版本与应用版本，
签名 DMG，验证签名与包内公钥配对，再生成并签名两个架构各自的 appcast。Sparkle 使用
`CFBundleVersion` 比较构建版本，使用 appcast 中完整的 tag 版本号展示更新。

GitHub Release 随安装包发布以下文件。

- `appcast-macos-arm64.xml`
- `appcast-macos-x86_64.xml`

包签名和 appcast 签名均为必需。签名工具复用 Swift Package Manager 已锁定和校验的 Sparkle 依赖。Apple 应用代码签名
继续沿用现有 CI 配置，Sparkle 的 Ed25519 密钥用于更新发布签名。

### Linux 原生包

Linux x86_64 原生包在 Ubuntu 24.04 上编译一次，deb 与 rpm 使用同一份应用目录。
原生包通过系统包管理器安装 WebKitGTK 6.0、mpv 和 FFmpeg。发行版的编解码器配置会影响视频播放和转码。
依赖版本不满足时可使用独立构建的 [Flatpak](flatpak.md)，无需自行替换系统库。

在已完成项目初始化的 Ubuntu 24.04 环境中，在仓库根目录执行以下命令。第一条会通过 apt 安装构建依赖。

```bash
bash scripts/ci/linux/install_dependencies.sh build
bash scripts/ci/linux/build.sh "v$(awk -F'[ +]+' '/^version:/ {print $2}' pubspec.yaml)"
```

构建脚本将产物写入 `dist/`。已有 Release 目录时也可单独运行 `python3 -m scripts.ci.linux.package --tag <版本标签>`，默认写入 `.artifacts/linux/`。打包时扫描主程序、插件、原生核心和网页进程的动态依赖。
Flutter 主进程使用 GTK 3，独立网页进程使用 GTK 4，二者不能混入同一个进程。
主程序需要优先链接系统的 `libgcc_s`，以免插件捕获异常时混用 Flutter 导出的部分异常处理函数。

安装验收需要从桌面入口和 `/usr/bin/fluxdo` 各启动一次，在没有构建目录的环境中打开网页、播放视频并测试 `fluxdo://` 链接。
用 `apt install ./fluxdo-linux-x86_64.deb` 或 `dnf install ./fluxdo-linux-x86_64.rpm` 安装本地文件，后续更新仍需安装新版文件。

### WinGet、Homebrew Cask 和 AUR

稳定版发布流程会运行 `scripts/ci/generate_distribution_manifests.py`，使用本次发布的真实安装包
计算 SHA-256，并将配置打包为 `fluxdo-package-managers.zip` 发布到 Release。

- `winget/manifests/` 包含 `Lingyan000.FluxDO` 的版本、英文元数据和 Inno Setup 安装清单，默认范围为当前用户。
  英文默认清单的 `PrivacyUrl` 指向 [Windows 版隐私政策](../PRIVACY.md)。提交前确认政策覆盖本版的数据处理方式，
  且清单中的 `main` 分支链接无需登录即可访问，详见 [WinGet 仓库政策 1.5.1](https://learn.microsoft.com/windows/package-manager/package/windows-package-manager-policies#151)。
  使用 WinGet 社区仓库当前推荐的 1.28.0 schema，并包含 schema 文件头。在 Windows 上验证安装、升级后，
  向 `microsoft/winget-pkgs` 提交清单。社区仓库接收后可使用 `winget install --id Lingyan000.FluxDO -e`。
- `homebrew/Casks/fluxdo.rb` 使用双架构 DMG，声明 `auto_updates true`，可放入维护者自己的 tap。
  [Lingyan000/homebrew-tap](https://github.com/Lingyan000/homebrew-tap) 已配置每六小时同步最新稳定版清单，
  并支持手动运行 `Sync FluxDO release`。工作流核验清单 ZIP 的 SHA-256，加载 Cask 后提交到 tap。
  首次包含清单的稳定版同步后，可使用 `brew install --cask Lingyan000/tap/fluxdo`。
  Homebrew 更新命令为 `brew upgrade --cask --greedy fluxdo`。官方 `homebrew/cask` 收录还要求产物通过 Gatekeeper 检查。
- `aur/fluxdo-bin/` 包含 `PKGBUILD` 和由 `makepkg --printsrcinfo` 生成的 `.SRCINFO`。
  Arch / Omarchy 用户可以在该目录执行 `makepkg -si`。配方校验同版本 deb 的 SHA-256，只提取 `usr/`，由 pacman 处理 Arch 依赖。
  维护者在干净环境验证后将这两个文件提交至 AUR。发布流程不会自动推送到 AUR。

清单需要同步到对应包源，完成后上述安装命令生效。

### 分发配置 CI

[分发检查](../.github/workflows/distribution-checks.yaml) 根据 PR 和 `dev`、`main` 分支推送的变更选择任务。手动运行和没有比较基线时覆盖全部分发检查。Linux 原生包与 Flatpak 分别验证，共用的桌面资源发生变化时同时验证两条路径。WebKitGTK 的生命周期检查在虚拟显示器中加载本地网页，检查滚动规则和窗口关闭后的对象释放。
它使用测试文件调用正式清单生成入口，核验 SHA-256、预发布版本拒绝逻辑和微软官方 JSON schema，
再分别在 macOS 上加载 Homebrew Cask、在 Windows 上使用官方 WinGet 1.29.380 执行 `winget validate`。
Linux 可先用 `bash scripts/ci/linux/install_dependencies.sh test` 安装测试依赖，再通过 `python3 -m unittest discover -s scripts/ci/linux` 构建测试包，验证预发布版本排序、动态依赖、安装入口和三种包的文件一致性。
测试清单只用于 CI 验证，正式发布清单由发版流程根据实际产物生成。

### WinGet 首次提交

稳定版发布后，下载并解压 `fluxdo-package-managers.zip`，在 Windows 上执行以下命令。
将 `<版本目录>` 替换为解压后的 `winget/manifests/l/Lingyan000/FluxDO/<版本号>`。

```powershell
winget validate --manifest <版本目录>
# 在管理员终端启用本地清单，再在普通用户终端执行安装验证。
winget settings --enable LocalManifestFiles
winget install --manifest <版本目录> --silent --accept-package-agreements --accept-source-agreements
```

检查当前用户安装范围、版本号、启动和卸载，并验证从上一版本升级。
确认没有同版本重复 PR 后，安装官方 WinGet Manifest Creator 并提交。

```powershell
winget install --id Microsoft.WingetCreate -e
wingetcreate submit --prtitle "New package: Lingyan000.FluxDO version <版本号>" --no-open <版本目录>
```

首次提交按工具提示完成 GitHub 登录，后续由微软社区验证流水线和维护者处理。
若要求签署贡献者协议，由账户持有人完成。每个 PR 只提交一个版本的三份清单。
普通仓库 `GITHUB_TOKEN` 的权限限定在当前仓库，当前流程通过提交工具完成跨仓库 PR。

### 正式发版后验证

- 检查两个架构的 DMG、签名 appcast 和清单 ZIP 均随 Release 发布，下载 URL 可访问。
- 安装首个包含 Sparkle 的正式版本，再用更高构建号版本验证 FluxDO 下载、签名校验、替换和重启。
  验证代理、跳过版本，以及应用升级后的登录和钥匙串访问。
- 运行 tap 同步工作流，验证真实 Cask 的全新安装与 `brew upgrade --cask --greedy fluxdo`。
- 在 Windows 上用真实 Release 清单验证静默安装和旧版本升级，提交 WinGet PR 后跟进官方验证。
