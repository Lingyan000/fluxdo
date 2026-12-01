# 插件工具与宿主兼容验证

日常插件开发使用独立仓库 https://github.com/Lingyan000/fluxdo-plugin-tools 。本目录只负责真实 QuickJS 与已发布 SDK 的宿主侧验证。

1. 在工具仓库执行 pnpm install --frozen-lockfile 和 pnpm build。
2. 设置 FLUXDO_PLUGIN_TOOLS 为工具仓库绝对路径；需要时设置 FLUXDO_DART 为主仓库 Dart SDK。
3. 在应用仓库执行 node tool/plugin_tools/check_sdk_contract.mjs 和 node --test tool/plugin_tools/native.test.mjs。

也可用 FLUXDO_PLUGIN_CLI 指向解压或安装后的 CLI 包进行同样的原生回归。测试只使用本地计数与假桥，不访问真实账号。工具仓库本身不要求 Dart。


完整设备集成：FLUXDO_PLUGIN_TOOLS=工具目录 flutter test test/modules/metaverse/metaverse_development_integration_test.dart。测试启动真实 CLI WebSocket，复用 App 会话与原生引擎；不依赖真实账号。

组件契约：dart run tool/plugin_tools/export_components.dart 由实际 DataSource 读取位置导出 JSON 与宿主 Dart 常量。--check 使用 `dart run tool/plugin_tools/export_components.dart test/fixtures/metaverse/sdk/components.json --check`。把 JSON 同步至工具 packages/sdk/schema/components.json。

RFW CLI 校验器：dart compile js -O2 tool/plugin_tools/rfw_validator.dart -o build/rfw-validator.js；复制至工具 packages/cli/vendor/rfw-validator.cjs。保留官方 RFW 与 Dart 许可证。CLI 使用官方解析器，不要求插件作者安装 Flutter。

SDK 测试宿主的 prelude.js 来自生产 metaverse_plugin_prelude.dart；check_sdk_contract.mjs 同时核对组件契约、前导脚本、SDK 类型和 API 示例覆盖。它实际调用 JS 导出并对照 `PluginMethod`，防止公开 API 有声明却没有生产处理器。后台任务调用策略由该枚举定义，处理器仍负责清单、权限及参数校验。

工具仓库与不可变提交由 `toolchain.json` 固定，CI 通过 `toolchain.mjs` 读取。更新工具引用时同时同步 SDK 夹具；完整契约（含兼容宿主引用）必须一致。已公开的 SDK 和插件包保持不可变，不为宿主内部重构重新签署同版本产物。工具仓的兼容宿主提交与应用联调使用的工具提交各自固定，避免两个仓库跟随浮动分支形成循环。

常规回归入口为 `node tool/ci/plugin_checks.mjs analyze|test|business`。Dart 模块和模拟业务测试按目录发现，新增测试无需修改工作流。测试内的真实网络、原生网络核心和外部脚手架用例仍要求显式环境开关；默认回归不访问真实账号或外部业务服务。跨平台运行时和固定视觉基线保留专门任务。

工作流先运行轻量的变更判断，并从 `mise.toml` 的 `[tools]` 读取固定 Flutter 版本，桌面和设备任务不再各自维护版本号。公共代码、主题、资源或构建输入变化时保守执行桌面回归；手机模拟器只覆盖引擎、运行时与设备壳输入。路径判断或版本读取失败会使汇总失败，不能当作“无关变更”跳过。分支保护可使用稳定的 `Plugin development result` 和 `Plugin mobile runtime result` 检查名。

## 市场展示图

市场展示素材由 `test/preview/plugin_market_screenshots_test.dart` 按需导出。它读取独立市场仓库的 `tools/previews/scenes.json`、插件界面、本地化及随包图标，使用生产组件和卡片外壳渲染。场景数据与示例图片留在市场仓库，宿主不携带第三方业务内容。字体通过 `PREVIEW_CJK_FONT` 指定本机中文字体文件，图片只走本地映射，不使用真实账号或远端服务。

```sh
flutter test --no-pub test/preview/plugin_market_screenshots_test.dart \
  --dart-define=PLUGIN_PREVIEW_CATALOG=/path/to/fluxdo-plugins \
  --dart-define=PLUGIN_PREVIEW_OUTPUT=build/plugin-market-previews
```

导出尺寸为 1080 × 1680，与市场缩略图的比例一致；页面内部保持标准文字缩放，介绍文字位于界面外，并标明模拟内容。字体或图片缺失、关键内容不可见、布局异常会中止导出。逐张检查图片后，再更新市场仓库的素材和固定提交地址。大字、错误态和加载态回归图保留在各自测试输出中，不直接作为市场宣传图。
