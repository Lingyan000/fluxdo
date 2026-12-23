# Android 标准免确认自更新补丁

基线为 pub.dev 官方 ota_update 7.1.0（2026-11-09 查询仍为最新稳定版）。保留上游 LICENSE、pubspec、Android 插件源码、lib、README 和 CHANGELOG；UPSTREAM_SHA256.json 记录复制前的摘要。README 与 CHANGELOG 仅清理行尾空白。

- 来源：https://pub.dev/packages/ota_update/versions/7.1.0
- API 依据：https://developer.android.com/reference/android/content/pm/PackageInstaller.SessionParams#setRequireUserAction(int)
- 应用启用 `usePackageInstaller`。Android 12+ 已允许本应用安装未知应用时，对自身更新请求 `USER_ACTION_NOT_REQUIRED`。应用声明 `UPDATE_PACKAGES_WITHOUT_USER_ACTION` 并注册非导出的安装结果接收器。签名、版本、目标 API 和系统限制继续由 Android 校验。
- 无法请求免确认更新时，直接用 [隐式 Intent](https://developer.android.com/training/basics/intents/sending) 打开已校验的 APK（`ACTION_VIEW`、`FileProvider` 和临时读取权限）。由 Android 按用户的默认设置选择安装器。
- `STATUS_PENDING_USER_ACTION` 附带的确认页绑定当前会话。优先将原 APK 交给默认安装器，交接成功后释放会话并忽略迟到的回调。无法交接时保留原会话确认入口。前台直接打开，后台提供通知入口，进程仍存活时也可通过 MainActivity 的 `onPostResume` 恢复。
- 使用可变、显式且按会话区分的安装结果 PendingIntent；提交失败释放会话，安装进度只接受当前会话。
- 修正上游 Java 与 Dart 对 `ALREADY_RUNNING_ERROR` / `INSTALLATION_ERROR` 的枚举顺序差异；错误流和订阅取消正确向下游传递。取消下载会通知原生停止；取消到提交之间检查下载归属，避免取消后继续安装。
- 安装会话只接受本应用包名；下载失败不会提交安装，重试不继承旧的 checksum 和 headers。
- 下载目录对齐 `context.getFilesDir()/ota_update`；先写 `.part` 临时文件并校验 SHA-256 与包名后再原子落盘。提供有效 SHA-256 且本地已有完整匹配的 APK 时直接跳过下载复用缓存；插件初始化时后台清理过期 `.part` 及 `versionCode <= 当前版本` 的旧包。
- 移除已无调用方的 `RequestPermissionsResultListener` 与插件清单中多余的 `INSTALL_PACKAGES`、`WRITE_EXTERNAL_STORAGE`；下载进度在拷贝流内按百分比变化节流上报，并用操作序号隔离每次任务。
- 安装会话写入与提交在后台单线程执行，以 `ActivityLifecycleCallbacks` 跟踪前台状态。会话提交异常、系统拦截或提前中止时，最多尝试一次默认安装器。签名冲突、包无效、设备不兼容或空间不足时直接报告错误。

## 验证

- 在仓库根目录运行 `flutter test --no-pub test/services/apk_download_service_test.dart` 验证下载和更新状态。
- 在 `android/` 下运行 `./gradlew :ota_update:testDebugUnitTest` 验证安装器选择、会话清理和通知恢复。

真机验收使用同签名、versionCode 递增的两个版本，发起更新的版本必须包含此补丁。设置默认 APK 安装器后，分别验证允许免确认更新和系统要求确认的情况。后台下载完成后，可点击通知或回到应用继续安装。外部安装器打开后，插件只能报告安装已发起，最终结果由安装器和系统决定。

升级上游时先移除覆盖，核对以上行为是否已合入，再决定是否保留补丁。
