# AGENTS.md

FluxDO 是 [Linux.do](https://linux.do/)（Discourse）的 Flutter 第三方客户端，覆盖 Android、iOS、macOS、Windows、Linux。
开发环境与日常命令见 [docs/development.md](docs/development.md)。

## 仓库结构

```
lib/
  pages/ widgets/       页面与组件
  providers/            Riverpod 状态
  services/             网络、Discourse API、平台能力
  models/               数据模型
  theme/                主题：ThemeSpec、界面风格、配色解析
  settings/             设置页定义与渲染
  l10n/modules/         国际化 arb 源文件（生成产物不入库）
  modules/              相对独立的功能模块（小程序、打赏等）
packages/
  fluxdo_render/        帖子 HTML 渲染与编辑器（独立 git 子模块）
  flux_ui/              自研控件、菜单、主题、材质、页面背景和通用手势
  common_ui/            窗口、本地化、页面转场、系统返回和宿主装饰
  app_icons/            图标库
core/                   原生核心 Cargo Workspace（Rust）
  fluxdo_core/          统一打包壳（唯一 cdylib / staticlib，产 libfluxdo_core）
  net_core/             网络核心（纯 rlib）
  highlight_core/       语法高亮核心（纯 rlib）
  svg_core/             复杂静态 SVG 光栅化核心（纯 rlib）
assets/themes/          内置主题 JSON（启动时自动扫描）
tool/                   mise 任务背后的 Dart 脚本
  package_patches/      第三方 pub 包标准补丁（自动应用到 .tooling/patched_packages）
test/architecture/      架构守卫测试
.agents/skills/         按需加载的工作流
```

## 命令

```sh
mise install             # 按 mise.toml 安装 Flutter / Rust / JDK 并同步 .tooling/flutter_sdk
mise init                # 新克隆 / 新 worktree 一键初始化（子模块 + SDK 链接 + bootstrap + sync）
mise r sync              # 第三方包补丁、pub get、增量 l10n、证书资源；mise dev / build 会自动执行
mise r patches           # 准备第三方 pub 包本地补丁；mise r patches:check 校验是否最新
mise r doctor            # 检查开发环境与生成产物
mise l10n                # 生成国际化代码；mise l10n:check 校验是否最新
mise analyze             # flutter analyze
mise test                # 工作区测试；参数透传给 flutter test
mise test:arch           # 全部架构守卫测试（提交前必跑）
mise dev / build         # flutter run / build（支持 mise dev macos 等简写）
```

新建 git worktree 后执行 `mise init`（会自动拉取 `packages/fluxdo_render` 子模块、同步 SDK 链接与生成 l10n），否则会出现大量与改动无关的编译错误。

## 约定

- **时间**：Discourse API 的时间都是 UTC。解析用 `TimeUtils.parseUtcTime()`，显示用 `TimeUtils` 的 `format*` 方法（`lib/utils/time_utils.dart`）；禁止直接 `DateTime.parse()` / `tryParse()`，禁止在 `TimeUtils` 之外调用 `.toLocal()`。
- **路由与弹窗**：使用 `InteractionPageRoute`、`showAppDialog`、`showAppBottomSheet` 等统一入口，不直接用 `MaterialPageRoute`、`showDialog`、`showModalBottomSheet`（[守卫](test/architecture/interaction_entry_points_test.dart)）。关闭根层弹框用 `Navigator.of(context, rootNavigator: true)` 或弹框自己的 context，裸 `pop` 会误关嵌套导航里的页面。
- **横向手势**：页面级横向分页使用 `flux_ui` 的 `DirectionalPageView` 和 `DirectionalTabBarView`。分页通过项目维护的 [Flutter 补丁](tool/flutter_patches/horizontal_drag.patch) 把 `DirectionalHorizontalDragGestureRecognizer` 交给原生 `Scrollable`，全屏返回、侧滑操作项和分类抽屉面板使用同一识别器。触摸起手须超过水平门槛（常规设备 `20~24dp`，纵向退出仍沿用设备原触摸阈值）且满足 `abs(dx) > 2.5 * abs(dy)`，分页甩动速度门槛为 `365 px/s`，横滑未成立时纵向先过阈值就退出本轮竞争，接管后允许反向拖回。内层进度条、菜单等控件保留各自的方向规则，手写识别器从当前 `MediaQuery` 读取设备触摸阈值。回归测试用较小的设备阈值分步拖动，同时检查控件响应与外层滚动或路由状态。图片缩放、文本选择、平台视图等专用手势单独评估。新增分页能力先扩展公共组件，存量原生分页按[守卫](test/architecture/directional_paging_entry_points_test.dart)中的逐文件基线只减不增，迁移后同步下调基线。
- **组件分层**：通用基础组件从 `packages/flux_ui` 导出，使用 `FluxTheme.of(context)`，与 `app_icons` 一样独立于 Material、Cupertino 和应用层。宿主适配放在 `common_ui`。见[组件规范](docs/component-guidelines.md)及[依赖守卫](test/architecture/flux_ui_dependencies_test.dart)。
- **Miuix 组件参考**：按使用场景查找对应组件和示例。基础系列和 Glass 系列都能覆盖时，布局、尺寸、状态反馈和动效以 Glass 系列源码为准。Glass 未覆盖或委托给基础组件的部分，再查基础系列。沿用 FluxDO 已确认的设计和主题设置，材质与模糊按场景决定。
- **主题 token**：颜色和圆角必须经过主题 token，同一块区域里的颜色、圆角保持一致。应用层圆角用 `context.shapes`，图标强调色用 `context.emphasis`，分类色用 `ColorUtils.category`。细则与新增主题见 [fluxdo-theme](.agents/skills/fluxdo-theme/SKILL.md)，守卫见 `test/architecture/` 下的 ratchet 测试。
- **界面图标**：先查 `AppIcons`，新增业务图标优先在 `packages/app_icons` 自绘，页面用 `AppIcon`。同一含义复用同一轮廓，操作用线框，选中态用 `fill`。元宇宙插件继续使用随包静态 SVG。画法、尺寸、字体兼容和验收见[图标规范](docs/icon-guidelines.md)及[架构守卫](test/architecture/app_icon_contract_test.dart)。
- **国际化**：界面文案一律走 arb，以 `zh` 为基准语言；只用文本插入的方式改 arb。流程见 [fluxdo-l10n](.agents/skills/fluxdo-l10n/SKILL.md)。
- 新增**内置静态 SVG** 时，将源文件直接放在 `assets/icons/`，AI 品牌和思考图标分别放在 `assets/ai_brands/`、`assets/icons/thinking/`。Flutter 构建时自动编译为 SI，界面用 `AppSvgAsset('assets/icons/my_icon.svg')` 按原路径加载。Flutter 只转换目录的直接子文件，新增子目录时在 `pubspec.yaml` 给该目录配置 `transformers: *svgToSi`。许可证等文本放在单独目录。
- **视觉变化需确认**：颜色、字号、字重、间距、动效等用户能察觉的变化，要先经维护者确认；不要在性能优化或重构中顺带修改。
- **不写硬编码白名单**：「需要处理哪些」从数据或类型推导，不靠手写常量列表。
- **原生核心（`core/`）**：`core/` 是统一 Cargo Workspace（共享唯一 `core/Cargo.lock` 与 `core/.cargo/config.toml`）。每个独立原生能力各成纯 `rlib` 子 crate（如 `net_core`、`highlight_core`），彼此不跨功能耦合、不单独产动态/静态库；统一由 `core/fluxdo_core` 打包壳聚合并导出 C ABI 为五端单一产物 `libfluxdo_core`（共享 Rust 运行时、公共依赖与跨 crate LTO 控体积），Dart 侧统一经 `lib/services/native/fluxdo_core_library.dart` 加载（[守卫](test/architecture/core_workspace_boundary_test.dart)）。
- **跨平台**：平台层改动要评估全部五个平台。
- **依赖**：新增或升级依赖时，先查 pub.dev 使用最新稳定版；不得擅自修改 SDK 约束。需向第三方 pub 包补充最小修复或扩展钩子时，优先在 `tool/package_patches/` 维护标准补丁文件（通过 `dart tool/package_patch.dart` 应用到 `.tooling/patched_packages/`，不改全局 `PUB_CACHE`），避免整包复制入库（详见 [tool/package_patches/README.md](tool/package_patches/README.md)）。
- **注释与提交信息**：使用中文；描述功能本身，不写「仿 XX」「XX 式」等特指其他产品的说法。
- **文档**：`docs/` 只放长期参考（入口文档、设计依据、长期契约）；会话过程、诊断输出、方案草稿不入库；内容从问题和约束出发分析，不以其他产品的做法为依据。见 [fluxdo-docs](.agents/skills/fluxdo-docs/SKILL.md)。

## 测试与验证

- 选择能覆盖改动的最小检查：相关测试文件加 `flutter analyze`。不要默认跑全量测试或完整构建，构建太慢，运行效果由维护者自己验证。
- 验证**持续任务**是否按实际需求启停。仍有使用者需要时不中断，需求消失后底层工作确实停止，需求恢复时能正常继续且不重复启动。
- 全量测试中存在与改动无关的存量失败。判断失败是否由自己引起，要在干净的 HEAD 上对比同一个用例。
- 改动 `packages/fluxdo_render` 时，验证流程（全量 golden、fixture 索引）见 [fluxdo-render](.agents/skills/fluxdo-render/SKILL.md)。
- 能机械检查的规则放进 `test/architecture/` 守卫测试。合理的存量用法通过基线计数豁免，只降不升。
- 网络回归 CI 已运行全部架构守卫和网络相关定向 analyze；尚未接入整个应用的全量测试与全量 analyze。提交前仍请自行运行 `flutter test test/architecture`。

## 提交

工作区里经常有别人并行未提交的改动。

- 只暂存自己改过的文件，禁止 `git add -A` / `git add .`。暂存后检查 `git diff --cached --stat`，行数明显异常就说明带上了无关改动。
- 按功能分笔提交；已推送的历史不改写。
- 提交信息不加 AI 工具的 `Co-Authored-By`；Claude Code 已在 `.claude/settings.json` 中关闭署名。
- 子模块 `packages/fluxdo_render` 先提交并推送，再在主仓提交子模块指针。
- 完整流程见 [fluxdo-commit](.agents/skills/fluxdo-commit/SKILL.md)。

## 编辑这些说明

- 规则只写在本文件，优先合并同类条目。具体缺陷用回归测试覆盖，只把能指导其他场景的长期原则写进来。`CLAUDE.md`、`GEMINI.md` 只用 `@AGENTS.md` 导入，不要往里面加内容。
- skill 放在 `.agents/skills/<名称>/SKILL.md`，frontmatter 只用标准字段（`name`、`description`、`license`、`compatibility`、`metadata`、`allowed-tools`）。`.claude/skills` 是指向该目录的软链。
- Windows 检出软链需要开启开发者模式，并设置 `core.symlinks=true`（新克隆：`git clone -c core.symlinks=true`；已有克隆：`git config core.symlinks true` 后执行 `git checkout -- .claude`）。否则 `.claude/skills` 会检出成纯文本文件，[守卫](test/architecture/agent_config_test.dart) 会失败。
