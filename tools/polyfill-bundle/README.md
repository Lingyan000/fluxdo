# WebView 兼容脚本与调试工具

`WebViewSettings` 按当前文档用途准备脚本。应用启动仅预热已经开启的调试工具。网页登录和小程序网页版会启动完整论坛，首次打开时才查询系统提供的内核版本。帖子嵌入、内置浏览器、应用自绘登录、后台请求、验证页和轻量小程序都不需要论坛补丁。测高、登录快照、交互通信等功能由各自的组件维护。

## 论坛文档

[Discourse 启动检测](https://github.com/discourse/discourse/blob/main/frontend/discourse/scripts/js/browser-detect.js)在应用初始化前运行。选中的脚本在主文档开始时执行，每次导航重新核对当前源，跳转到外部身份提供方时不应用补丁。内核版本来自系统接口，避免被自定义 UA 干扰。

| 内核 | 准备的资源 |
|---|---|
| Android WebView / Windows WebView2 119 起、Safari 16.7 起 | 无 |
| Chromium 89–118、Safari 16.4–16.6 | `compat-polyfill.js` |
| 更旧、无法确定版本、Linux WebKitGTK | `compat-polyfill.js` 和 `compat-importmaps.js` |

- 免注入范围参考 [Discourse 2025 年的兼容要求](https://meta.discourse.org/t/358131)。这是当前选包依据，不保证今后所有插件都能在该版本运行。
- `src/index.js` 只为实际用到且缺失的 API 加载对应 core-js 模块。`src/discourse-compat.js` 针对老内核连续执行的 CSS 启动检测临时适配，匹配结束或 DOM 就绪时恢复。它无法补齐浏览器本身的 CSS 排版或语法解析能力。
- `src/importmaps.js` 在内核不支持 import maps 时才准备 head 并启动模块加载器。若文档开始时尚无根节点，监听其首次插入，随即断开监听并启动加载器，避免等到页面加载完成才处理模块映射。
- 版本查询结果和单个资源的读取在进程内复用。无需补丁的页面可以使用空脚本列表。必需资源加载失败时允许下次重试，Windows 的专用 WebView2 环境始终独立检查。

## 可选调试

启用详细日志且页面注册了接收器时，`error-reporter.js` 在兼容补丁前记录原生能力。开启 Eruda 时，`eruda.js` 最后执行。调试脚本的加载失败不阻塞业务。脚本不统一改写网页的跨域请求属性。

## 构建与验证

在本目录使用 pnpm 8 和已锁定的依赖构建。产物提交到 `assets/polyfill/`，运行客户端无需 Node。

```sh
pnpm install --frozen-lockfile
pnpm build
```

调整版本范围时同步检查 `lib/services/webview_compat.dart` 与 `test/services/webview_scripts_test.dart`。修改补丁时验证有无原生能力、跨源跳转、登录启动和第三方脚本加载。轻量宿主在请求内部处理取消和超时，对应测试在 `test/modules/mini_apps/mini_app_lightweight_host_test.dart`。
