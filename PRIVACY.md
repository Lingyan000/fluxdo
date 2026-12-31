# FluxDO Privacy Policy for Windows

[简体中文](#简体中文)

FluxDO is an unofficial client for Linux.do. This policy describes how the Windows app, including version 0.2.30, handles your data. [Linux.do’s privacy policy](https://linux.do/privacy) covers the forum’s own use of data.

## Signing in

FluxDO sends your login details and any verification codes to Linux.do for authentication. If you use another sign-in provider, you sign in with that provider. Cloudflare and hCaptcha may process network and browser information to verify requests.

FluxDO stores session cookies on disk and shares them with its embedded browser to keep you signed in. It uses the operating system’s secure storage for saved login credentials and authorization keys.

On the password form, select **Remember password** to save your username and password. In the built-in web login, **Auto-fill login** is on by default in 0.2.30 and can save your credentials when you click the login button. You can turn it off in Preferences and remove saved credentials separately on the login screen.

## Reading and posting

FluxDO requests your profile, browsing history, bookmarks, messages and notifications from Linux.do. It sends searches, topic and post identifiers, reading progress and time spent reading to provide search, history and unread counts. It also sends your drafts, posts, replies, messages, votes and bookmark changes to the forum as you use those features.

Images and attachments can upload to Linux.do or its storage provider while you compose, before you publish. Uploads can include file names and embedded metadata. Check files before attaching them. Forum permissions and your chosen recipients determine who can see the content you share.

## Other connections

Services that receive a request can see your IP address and request details. Which services are involved depends on the content you open and your settings.

- Update checks contact GitHub or your configured mirror. You can disable automatic checks. Websites, embedded media, fonts and stickers can load from their respective hosts. Rendering a Mermaid diagram can send its source to Kroki or mermaid.ink.
- AI features can send prompts, conversation history, post content or unpublished drafts to the provider you configure. Notion sync sends selected content to your workspace, including bookmarked posts if automatic sync is enabled.
- Mini apps and connected Linux.do services such as Credit and CDK process the account details and actions needed for the features you use. Configured DNS resolvers receive domain queries and proxies handle traffic routed through them.
- Optional clipboard link detection checks text locally for Linux.do topic links and remembers a hash to avoid repeated prompts. It asks before opening a link.

## Local data, diagnostics and deletion

FluxDO keeps preferences, local drafts, browser data, cached images, bookmarks, chats and AI conversations on your device. These can remain until replaced or cleared. The app’s web history list holds up to 200 entries in 0.2.30. Use the browser’s history controls to remove entries and **Data Management** to clear image caches, AI conversations or session cookies.

Signing out clears the local forum session and requests sign-out from Linux.do. A Cloudflare verification cookie may remain. Signing out leaves separately saved passwords and other local data in place. Review active sessions and authorized apps on Linux.do if you need to revoke access.

The Windows app does not automatically send usage analytics or crash reports to the FluxDO maintainers. It keeps diagnostic logs locally, including timestamps, network events, errors and stack traces. Version 0.2.30 rotates the main log at 2 MiB. At startup, it attempts to delete app log files that have gone 14 days without a change. You can clear logs in **App Logs**. Review any logs you share, as filtering can miss personal details.

Uninstalling may leave files in your Windows profile. Delete downloads and exported copies separately. **Settings backups can contain plain-text API keys, proxy passwords and Notion tokens.** Keep them private. To remove data already sent to a service, use its account or content controls or contact its operator. Clearing local data does not delete those copies.

For questions about the client, contact the maintainers through [FluxDO Issues](https://github.com/Lingyan000/fluxdo/issues). Issues are public. Leave out personal information, credentials and unedited logs.

## 简体中文

### FluxDO Windows 版隐私政策

FluxDO 是 Linux.do 的非官方客户端。本政策说明 Windows 客户端（包括 0.2.30 版）如何处理你的数据。论坛自身如何使用数据，见 [Linux.do 隐私政策](https://linux.do/privacy)。

### 登录与凭据

FluxDO 会将登录信息和验证码提交给 Linux.do 进行身份验证。使用第三方登录时，你会在相应服务完成认证。Cloudflare 和 hCaptcha 可能会处理网络和浏览器信息以验证请求。

为了保持登录状态，FluxDO 将会话 Cookie 保存在本机文件中，并与内置浏览器同步。客户端使用操作系统的安全存储保存登录凭据和授权密钥。

使用密码登录表单时，勾选「记住密码」即可保存账号和密码。0.2.30 版默认开启「自动填充登录」，在内置网页登录时，点击登录按钮就可能保存账号和密码。你可以在偏好设置中关闭自动填充，并在登录页单独清除已保存的账号和密码。

### 阅读与发帖

FluxDO 从 Linux.do 获取个人资料、浏览历史、书签、消息和通知。为了提供搜索、浏览记录和未读计数，客户端会向论坛发送搜索词、话题和帖子编号、阅读进度与停留时间。使用对应功能时，客户端还会向论坛提交草稿、帖子、回复、消息、投票和书签变更。

图片和附件可能在编辑时就上传到 Linux.do 或其存储服务商，无需等到正式发表。上传内容可能包含文件名和文件内嵌的元数据，请在添加附件前检查。论坛权限和你选择的接收人决定谁能看到分享的内容。

### 其他网络连接

接收请求的服务可以看到你的 IP 地址和请求信息。实际连接的服务取决于打开的内容和你的设置。

- 检查更新时会访问 GitHub 或你配置的镜像。你可以关闭自动检查。网页、嵌入媒体、字体和贴纸可能从各自的托管服务加载。渲染 Mermaid 图表时可能将图表源码发送给 Kroki 或 mermaid.ink。
- AI 功能可能将提示词、对话历史、帖子内容或尚未发布的草稿发送给你配置的服务商。Notion 同步会把选中的内容发送到你的工作区。开启自动同步后，收藏的帖子也可能同步过去。
- 小程序以及 Linux.do 的 Credit、CDK 等关联服务会处理相应功能所需的账号信息和操作。配置的 DNS 服务接收域名查询，代理服务处理通过它转发的流量。
- 可选的剪贴板链接检测会在本机检查文本中是否有 Linux.do 话题链接，并保存哈希值以避免重复提示。打开链接前会征求你的同意。

### 本机数据、诊断与删除

FluxDO 在设备上保存偏好设置、本地草稿、浏览器数据、图片缓存、书签、聊天记录和 AI 对话。这些数据可能一直保留到被替换或清除。0.2.30 版的网页历史列表最多保留 200 条记录。你可以在内置浏览器中删除历史记录，在「数据管理」中分别清理图片缓存、AI 对话或会话 Cookie。

退出登录会清除本机论坛会话，并向 Linux.do 请求注销该会话。客户端可能保留 Cloudflare 验证 Cookie。已单独保存的密码和其他本地数据仍会保留。如需撤销访问权限，请在 Linux.do 检查活跃会话和已授权应用。

Windows 客户端不会自动向 FluxDO 维护者发送使用统计或崩溃报告。客户端在本地记录时间、网络事件、错误和调用栈等诊断信息。0.2.30 版的主日志达到 2 MiB 时会轮换，启动时会尝试删除至少 14 天未修改的日志文件。你可以在「应用日志」中清除日志。过滤后仍可能留有个人信息，分享前请先检查。

卸载后，Windows 用户目录中可能仍有残留文件。下载和导出的副本需要单独删除。**设置备份可能包含明文 API 密钥、代理密码和 Notion 令牌，请妥善保管。** 清除本机数据不会删除已发送给其他服务的副本。请使用相应服务的账号或内容管理功能删除，或联系其运营方。

如对客户端有疑问，请通过 [FluxDO Issues](https://github.com/Lingyan000/fluxdo/issues) 联系维护者。这里的内容公开可见，请勿提交个人信息、凭据或未经检查的日志。
