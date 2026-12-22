package com.github.lingyan000.fluxdo

import android.app.UiModeManager
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.Choreographer
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.window.SplashScreenView
import android.webkit.CookieManager as WebCookieManager
import android.webkit.WebView
import androidx.webkit.CookieManagerCompat
import androidx.webkit.WebSettingsCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.time.Duration
import java.time.Instant
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterFragmentActivity() {

    companion object {
        private const val TAG = "AppLink"
        private const val RENDER_TAG = "RenderBackend"
        private const val RAW_COOKIE_CHANNEL = "com.fluxdo/raw_cookie"
        private const val WEBAUTHN_CHANNEL = "com.fluxdo/webauthn"

        // 渲染后端回退开关的存储位置。shared_preferences 在 Android 侧的
        // 原生文件名与键前缀是插件约定；键名与 Dart 侧
        // PreferencesNotifier._renderGlesBackendKey 保持一致。
        const val RENDER_GLES_PREFS_FILE = "FlutterSharedPreferences"
        const val RENDER_GLES_PREF_KEY = "flutter.renderer_gles"

        // 启动快路：只存一个 boolean 的独立小文件。
        //
        // provideFlutterEngine 在引擎创建前、主线程上同步执行，而
        // getSharedPreferences 首次读取会同步解析整个 XML。
        // FlutterSharedPreferences 里装着全部应用偏好（已近百项），
        // 为一个开关解析它 —— 而且是 **每次冷启动都解析**，
        // 包括永远不会开这个开关的绝大多数用户 —— 是不必要的。
        //
        // Dart 侧写入时双写：插件自己那份（供 Dart 读）+ 这份快照
        // （供启动路径读）。快照缺失时回退到插件文件，保证老版本升级
        // 上来、快照尚未生成时仍能正确读到用户已有的设置。
        const val RENDER_FAST_PREFS_FILE = "render_backend_fast"
        const val RENDER_FAST_PREF_KEY = "renderer_gles"

        /**
         * 读兼容模式开关，优先读只含一个 boolean 的快照文件。
         *
         * 快照不存在（旧版本升级上来、还没经过一次 Dart 写入）时才回退去
         * 解析插件的大文件，保证设置不丢。
         */
        internal fun isGlesCompatEnabled(context: Context): Boolean {
            val fast = context.getSharedPreferences(RENDER_FAST_PREFS_FILE, Context.MODE_PRIVATE)
            if (fast.contains(RENDER_FAST_PREF_KEY)) {
                return fast.getBoolean(RENDER_FAST_PREF_KEY, false)
            }
            return context.getSharedPreferences(RENDER_GLES_PREFS_FILE, Context.MODE_PRIVATE)
                .getBoolean(RENDER_GLES_PREF_KEY, false)
        }

        // 已登记的启动屏主题（只存一个短字符串的独立小文件，onCreate 同步读）
        private const val SPLASH_PREFS_FILE = "launch_splash"
        private const val SPLASH_REGISTERED_KEY = "registered_theme"
        private const val SPLASH_NIGHT_MODE_KEY = "night_mode"

        // 原生描线播完后多停的时长（约两帧）
        private const val SPLASH_HOLD_MARGIN_MS = 34L
        // 透明背景帧提交后等待上屏的刷新次数
        private const val SPLASH_PRESENT_FRAMES = 2
        // 等 Dart 改为从头描线的最长时间
        private const val SPLASH_RESTART_TIMEOUT_MS = 300L
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // 本次启动屏用的是"上次登记"的主题：登记过即播放了 logo 描线动画。
        // 必须在 super.onCreate 之前确定——引擎在其中创建，Dart 启动即会来问
        nativeSplashLogo = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            getSharedPreferences(SPLASH_PREFS_FILE, MODE_PRIVATE)
                .getString(SPLASH_REGISTERED_KEY, null) != null
        super.onCreate(savedInstanceState)
        if (nativeSplashLogo) holdSplashUntilLogoDrawn()
        // 每次启动按当前启用的图标同步一次，覆盖升级、备份恢复等未经切换通道的变化
        syncSplashScreenTheme()
    }

    // ======================== 启动屏交接 ========================
    //
    // Android 13+ 原生启动屏播放 logo 描线（与 Flutter 启动页同源生成）。
    // Flutter 首帧若早于描线播完，原生屏停留到播完再撤下；Flutter 下层已是
    // 同一帧的完整 logo。先提交透明背景帧，再释放原生 logo 的独立 Surface，
    // 避免 Surface 先消失、背景后撤下时露出一帧空底。
    // 撤下后通知 Dart 开始光晕、角标与退场，并附上本次交接时序写入日志。
    // 系统仍可能改用无图标的纯色启动屏，此时先让 Dart 改为从头描线再撤下。

    private val SPLASH_CHANNEL = "com.github.lingyan000.fluxdo/splash"
    private var nativeSplashLogo = false
    private var nativeSplashRemoved = false
    private var splashChannel: MethodChannel? = null

    /**
     * 把应用内深浅色设置告知系统（Android 12+）。系统持久化该设置，绘制启动屏
     * 时据此选用 -night 资源，原生启动屏与 Flutter 启动页的深浅色一致。
     * 跟随系统传 MODE_NIGHT_AUTO（系统映射为不覆盖，沿用全局配置）。
     * Activity 声明了 uiMode 配置变更，不会因此重建；值未变时不重复设置。
     */
    private fun applyNightMode(mode: String?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        val value = when (mode) {
            "light" -> UiModeManager.MODE_NIGHT_NO
            "dark" -> UiModeManager.MODE_NIGHT_YES
            else -> UiModeManager.MODE_NIGHT_AUTO
        }
        val prefs = getSharedPreferences(SPLASH_PREFS_FILE, MODE_PRIVATE)
        if (prefs.getInt(SPLASH_NIGHT_MODE_KEY, -1) == value) return
        try {
            getSystemService(UiModeManager::class.java).setApplicationNightMode(value)
            prefs.edit().putInt(SPLASH_NIGHT_MODE_KEY, value).apply()
        } catch (e: Exception) {
            Log.w("LaunchSplash", "同步应用深浅色设置失败: ${e.message}")
        }
    }

    private fun holdSplashUntilLogoDrawn() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        splashScreen.setOnExitAnimationListener { view ->
            val exitAt = SystemClock.uptimeMillis()
            if (view.iconView == null) {
                // 纯色启动屏：原生没画 logo，Flutter 下层的完整 logo 不能直接露出
                nativeSplashLogo = false
                val trace = mutableMapOf<String, Any?>("iconShown" to false)
                requestStrokeRestart {
                    trace["heldMs"] = SystemClock.uptimeMillis() - exitAt
                    revealFlutterBeforeRemovingSplash(view, trace)
                }
                return@setOnExitAnimationListener
            }
            val start = view.iconAnimationStart
            val duration = view.iconAnimationDuration
            // 系统记录的起点可能早于描线实际上屏，多留一点余量再撤下
            val remaining = if (start != null && duration != null) {
                (duration - Duration.between(start, Instant.now())).toMillis()
            } else {
                0L
            }
            val delay = if (start != null && duration != null) {
                (remaining + SPLASH_HOLD_MARGIN_MS).coerceAtLeast(0L)
            } else {
                0L
            }
            val trace = mutableMapOf<String, Any?>(
                "iconShown" to true,
                "remainingMs" to remaining,
            )
            view.postDelayed({
                trace["heldMs"] = SystemClock.uptimeMillis() - exitAt
                revealFlutterBeforeRemovingSplash(view, trace)
            }, delay)
        }
    }

    /** 请 Dart 把启动页改为从空白描线，确认画好后（或超时）再继续 */
    private fun requestStrokeRestart(then: () -> Unit) {
        val channel = splashChannel
        if (channel == null) {
            then()
            return
        }
        var done = false
        val finish = Runnable {
            if (done) return@Runnable
            done = true
            then()
        }
        mainHandler.postDelayed(finish, SPLASH_RESTART_TIMEOUT_MS)
        val ack = {
            mainHandler.removeCallbacks(finish)
            finish.run()
        }
        channel.invokeMethod("restartStroke", null, object : MethodChannel.Result {
            override fun success(result: Any?) = ack()
            override fun error(code: String, message: String?, details: Any?) = ack()
            override fun notImplemented() = ack()
        })
    }

    @androidx.annotation.RequiresApi(Build.VERSION_CODES.TIRAMISU)
    private fun revealFlutterBeforeRemovingSplash(
        view: SplashScreenView,
        trace: MutableMap<String, Any?>,
    ) {
        val revealAt = SystemClock.uptimeMillis()
        val remove = Runnable {
            if (nativeSplashRemoved) return@Runnable
            view.remove()
            nativeSplashRemoved = true
            trace["revealToRemoveMs"] = SystemClock.uptimeMillis() - revealAt
            splashChannel?.invokeMethod("removed", trace)
        }
        if (isDestroyed || !view.isAttachedToWindow) {
            trace["detached"] = true
            remove.run()
            return
        }

        // FlutterActivity 已等到 Flutter 首帧才允许 Android 绘制。
        // 此时下层已有完整 logo；只清背景，保留上层原生 logo 覆盖交接。
        // 不能设置整个 view 的 alpha：SplashScreenView 会连独立图标 Surface 一起改。
        view.setBackgroundColor(Color.TRANSPARENT)
        if (view.isHardwareAccelerated) {
            view.viewTreeObserver.registerFrameCommitCallback {
                // 提交不等于上屏：再等两次刷新，确保透明背景帧已显示，
                // 图标 Surface 才释放。移除走主线程消息，不在绘制回调内改视图树。
                mainHandler.post {
                    afterFrames(SPLASH_PRESENT_FRAMES) { mainHandler.post(remove) }
                }
            }
            view.invalidate()
        } else {
            // 软件渲染没有提交回调：跨过一次完整绘制，再在下一帧移除。
            view.postOnAnimation { view.postOnAnimation(remove) }
        }
    }

    private fun afterFrames(frames: Int, action: () -> Unit) {
        if (frames <= 0) {
            action()
            return
        }
        Choreographer.getInstance().postFrameCallback { afterFrames(frames - 1, action) }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // 强制重新分发 WindowInsets，修复 Android 15 旋转后 FlutterView 高度不更新的问题
        window.decorView.requestApplyInsets()
    }

    // 修复 Android 14+ 预见式返回手势进行中时, 锁屏 / 切后台导致 UI 卡死
    // 根因: 系统不会在 Activity 进入 stopped 时补发 onBackCancelled, Flutter 引擎
    //       不知道手势已中断, Dart 路由 AnimationController 卡在 0.x 中间值,
    //       回前台后整个 UI 无响应 (参见 flutter/flutter#161040 / #105561)
    // 方案: stop 前主动广播 cancelBackGesture, Dart 端 reverse 复位
    //       手势未进行时调用也安全, 引擎会忽略
    override fun onStop() {
        interactiveKeyboardChannel?.cancel()
        try {
            flutterEngine?.backGestureChannel?.cancelBackGesture()
        } catch (e: Throwable) {
            Log.w(TAG, "cancelBackGesture on stop failed: ${e.message}")
        }
        super.onStop()
    }

    private val CHANNEL = "com.github.lingyan000.fluxdo/browser"
    private val CRASHLYTICS_CHANNEL = "com.github.lingyan000.fluxdo/crashlytics"
    private val RENDER_BACKEND_CHANNEL = "com.github.lingyan000.fluxdo/render_backend"
    private val ICON_CHANNEL = "com.github.lingyan000.fluxdo/app_icon"
    private val mainHandler = Handler(Looper.getMainLooper())
    private var ownsProvidedFlutterEngine = false
    private var interactiveKeyboardChannel: InteractiveKeyboardChannel? = null
    private var browserSafeAreaChannel: BrowserSafeAreaChannel? = null
    private var webViewSurfaceChannel: WebViewSurfaceChannel? = null
    private var cfNativeClickChannel: CfNativeClickChannel? = null
    private var publicFileChannel: PublicFileChannel? = null
    private var mediaTranscodeBinding: MediaTranscodeChannel.Binding? = null

    // Cookie IPC 专用后台线程。CookieManager 的 getCookie / setCookie /
    // getCookieInfo 可从任意线程调用(Chromium cookie store 在自己的 IO
    // 线程上工作,调用线程只是发起+等待),setCookie 的 ValueCallback 只要求
    // 发起线程带 Looper — HandlerThread 两者都满足(React Native
    // ForwardingCookieHandler 同款设计,flutter_inappwebview 的注释也确认
    // "done on a background thread as needed")。
    //
    // 此前整段跑在平台主线程:cf_clearance 周期轮询 / priming 逐 cookie
    // 三段式 / sweep 的每一次 getCookie/setCookie 都在挤 vsync 分发,
    // 撞上滚动帧即 vsyncOverhead 型掉帧。下沉后平台主线程零 cookie 工作。
    private var cookieThread: HandlerThread? = null
    private var cookieHandler: Handler? = null

    @Synchronized
    private fun onCookieThread(block: () -> Unit) {
        val handler = cookieHandler ?: run {
            val thread = HandlerThread("fluxdo-cookie").also { it.start() }
            cookieThread = thread
            Handler(thread.looper).also { cookieHandler = it }
        }
        handler.post(block)
    }

    override fun onPostResume() {
        super.onPostResume()
        // 后台更新需要系统确认时，恢复此前未能展示的安装页面。
        sk.fourq.otaupdate.InstallResultReceiver.resumePendingConfirmation(this)
    }

    override fun onDestroy() {
        publicFileChannel?.unbind(
            activity = this,
            engineDestroying = shouldDestroyEngineWithHost(),
        )
        publicFileChannel = null
        if (shouldDestroyEngineWithHost()) {
            mediaTranscodeBinding?.unbind(engineDestroying = true)
            mediaTranscodeBinding = null
        }
        cookieThread?.quitSafely()
        cookieThread = null
        cookieHandler = null
        super.onDestroy()
    }

    // SAF「另存为」建档结果先给 PublicFileChannel 认领,不是它的再交给插件
    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (publicFileChannel?.handleActivityResult(requestCode, resultCode, data) == true) return
        if (PublicFileChannel.isOwnedSafRequestCode(requestCode)) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        HcppOverlayWorkaroundFlutterJNI.unbindHost(flutterEngine)
        publicFileChannel?.unbind(
            activity = this,
            engine = flutterEngine,
            engineDestroying = shouldDestroyEngineWithHost(),
        )
        publicFileChannel = null
        mediaTranscodeBinding?.unbind(
            engine = flutterEngine,
            engineDestroying = shouldDestroyEngineWithHost(),
        )
        mediaTranscodeBinding = null
        splashChannel?.setMethodCallHandler(null)
        splashChannel = null
        interactiveKeyboardChannel?.dispose()
        interactiveKeyboardChannel = null
        browserSafeAreaChannel?.dispose()
        browserSafeAreaChannel = null
        webViewSurfaceChannel?.dispose()
        webViewSurfaceChannel = null
        cfNativeClickChannel?.dispose()
        cfNativeClickChannel = null
        MiniAppWindows.detach()
        FairMemoryReceiver.detachEngine(flutterEngine)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // 渲染后端兼容开关（设置-高级「Skia/OpenGL ES 渲染兼容模式」）。
    // 开启后以 --enable-impeller=false 创建引擎，让 Release 版使用
    // Skia/OpenGL ES，绕开部分 Mali Vulkan 驱动在纹理/表面销毁时的
    // SIGABRT 竞态（mali-event-hand 线程 destroyed mutex）。
    // 偏好不经 Dart，冷启动即生效。
    // 关闭时返回 null，由 embedding 走默认后端创建路径。开启时引擎
    // 由当前 Activity 创建并持有，必须随宿主销毁，避免 embedding 将其
    // 视为可长期复用的外部引擎而泄漏原生/GPU 资源。
    override fun provideFlutterEngine(context: Context): FlutterEngine? {
        if (!isGlesCompatEnabled(context)) return null
        ownsProvidedFlutterEngine = true
        Log.i(RENDER_TAG, "启用 Skia/OpenGL ES 兼容模式（--enable-impeller=false）")
        return FlutterEngine(context, arrayOf("--enable-impeller=false"))
    }

    override fun shouldDestroyEngineWithHost(): Boolean =
        // 只接管本 Activity 自己创建的引擎；其余情况（含缓存引擎）仍委托
        // embedding 的默认所有权语义，不能简化为直接返回 true。
        ownsProvidedFlutterEngine || super.shouldDestroyEngineWithHost()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        HcppOverlayWorkaroundFlutterJNI.bindHost(this, flutterEngine)
        browserSafeAreaChannel?.dispose()
        browserSafeAreaChannel = BrowserSafeAreaChannel(flutterEngine)
        webViewSurfaceChannel?.dispose()
        webViewSurfaceChannel = WebViewSurfaceChannel(flutterEngine)
        // 验证页替用户点 Turnstile 勾选框（设置里开启后才会被调用）
        cfNativeClickChannel?.dispose()
        cfNativeClickChannel = CfNativeClickChannel(flutterEngine)
        splashChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SPLASH_CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "state" -> result.success(
                        mapOf("nativeLogo" to nativeSplashLogo, "removed" to nativeSplashRemoved)
                    )
                    "setNightMode" -> {
                        applyNightMode(call.argument<String>("mode"))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MiniAppWindows.attach(this, flutterEngine.dartExecutor.binaryMessenger)
        interactiveKeyboardChannel?.dispose()
        interactiveKeyboardChannel = InteractiveKeyboardChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        // 公平内存预警 → Dart 标准 memoryPressure 的转发依赖 engine 引用
        FairMemoryReceiver.attachEngine(flutterEngine)
        // 媒体转码通道(音视频压缩到站点上限:media3 Transformer 硬编)
        mediaTranscodeBinding?.unbind(engine = flutterEngine)
        mediaTranscodeBinding = MediaTranscodeChannel.register(
            applicationContext,
            flutterEngine,
        )
        // AVIF 解码(后台任务队列,避开系统解码器让 UI 线程等 IO 线程)
        AndroidAvifChannel.register(flutterEngine.dartExecutor.binaryMessenger)
        // 公共文件落盘通道(MediaStore 下载目录 / SAF 另存为 / 打开 content uri)
        publicFileChannel?.unbind(activity = this)
        publicFileChannel = PublicFileChannel.bind(this, flutterEngine)
        PluginFileChannel.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        AndroidSecretStoreChannel.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        NetworkRouteChannel.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        // 会话通知快捷方式(系统通知左侧显示发送者头像)
        ConversationShortcutChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "openDefaultLinkSettings" -> result.success(openDefaultLinkSettings())
                "openNotificationSettings" -> {
                    try {
                        val intent = if (android.os.Build.VERSION.SDK_INT >= 26) {
                            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
                            if (manager.areNotificationsEnabled() && manager.getNotificationChannel("metaverse_plugins") != null) {
                                Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                    .putExtra(Settings.EXTRA_CHANNEL_ID, "metaverse_plugins")
                            } else {
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            }
                        } else {
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "openInBrowser" -> {
                    val url = call.argument<String>("url")
                    if (url != null) {
                        val success = openInExternalBrowser(url)
                        result.success(success)
                    } else {
                        result.error("INVALID_URL", "URL is null", null)
                    }
                }
                "resolveAppLink" -> {
                    val url = call.argument<String>("url")
                    if (url != null) {
                        result.success(resolveAppLink(url))
                    } else {
                        result.error("INVALID_URL", "URL is null", null)
                    }
                }
                "launchAppLink" -> {
                    val url = call.argument<String>("url")
                    if (url != null) {
                        result.success(launchAppLink(url))
                    } else {
                        result.error("INVALID_URL", "URL is null", null)
                    }
                }
                // 展示登录二维码期间置 FLAG_SECURE:防截屏/录屏/最近任务缩略图
                "setSecureScreen" -> {
                    val secure = call.argument<Boolean>("secure") ?: false
                    runOnUiThread {
                        if (secure) {
                            window.setFlags(
                                WindowManager.LayoutParams.FLAG_SECURE,
                                WindowManager.LayoutParams.FLAG_SECURE,
                            )
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CRASHLYTICS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "setCrashlyticsEnabled" -> {
                    val enable = call.argument<Boolean>("enabled") ?: false
                    FluxdoApplication.setCrashlytics(enable)
                    result.success(null)
                }
                // 崩溃/ANR 现场的页面上下文:线上事件的 customKeys 一直是空的,
                // ANR 主线程栈又全是 framework 帧,没有这个就不知道用户当时在哪。
                "setCrashContext" -> {
                    FluxdoApplication.setCrashContext(
                        call.argument<String>("route"),
                        call.argument<String>("routeTrail"),
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 渲染崩溃自动识别。与 Crashlytics 无关：纯本地判断、零网络，
        // 所有用户都需要被提醒，不能挂在采集开关下。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, RENDER_BACKEND_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                // 扫描上次退出记录，返回是否应弹窗建议开启兼容模式。
                // 扫描会读 tombstone（磁盘 IO），必须放后台线程。
                "checkRenderCrashSuggestion" -> {
                    // 一次性后台线程:检测在整个进程生命周期只跑一两次,
                    // 不值得为它常驻一条 HandlerThread。
                    Thread({
                        val suggest = try {
                            val gpu = RenderCrashDetector.detectGpuIdentity()
                            RenderCrashDetector.scan(applicationContext, gpu)
                            RenderCrashDetector.consumePendingSuggestion(applicationContext)
                        } catch (e: Throwable) {
                            Log.w(RENDER_TAG, "渲染崩溃检测失败: ${e.message}")
                            false
                        }
                        mainHandler.post { result.success(suggest) }
                    }, "fluxdo-render-detect").start()
                }
                // 设置页的「建议开启」标记（不会被消费）
                "hasDetectedRenderCrash" -> {
                    Thread({
                        val detected = try {
                            RenderCrashDetector.hasDetectedRenderCrash(applicationContext)
                        } catch (e: Throwable) {
                            false
                        }
                        mainHandler.post { result.success(detected) }
                    }, "fluxdo-render-detect").start()
                }
                // 用户选了「暂不开启」，不再自动弹窗
                "dismissRenderCrashSuggestion" -> {
                    RenderCrashDetector.markUserDismissed(applicationContext)
                    result.success(null)
                }
                // Dart 写入偏好后同步启动快照，供下次冷启动快速读取
                "syncRenderGlesFlag" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    getSharedPreferences(RENDER_FAST_PREFS_FILE, Context.MODE_PRIVATE)
                        .edit()
                        .putBoolean(RENDER_FAST_PREF_KEY, enabled)
                        .apply()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ICON_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "setAlternateIcon" -> {
                    val iconName = call.argument<String?>("iconName")
                    try {
                        setAlternateIcon(iconName)
                        result.success(true)
                    } catch (e: Exception) {
                        Log.e("AppIcon", "切换图标失败: ${e.message}", e)
                        result.error("ICON_CHANGE_FAILED", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Raw Set-Cookie 写入通道
        // 直接传原始 Set-Cookie 头给 Android CookieManager，保留 host-only 等完整语义
        // v0.4.0 扩展: 增加 nukeAllVariants / deleteExactCookie / getAllCookieInfos
        //              / countCookiesByName 用于 Sentinel 内核
        //              (设计依据: docs/cookie-sync-design-v0.4.0.md §5.4)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, RAW_COOKIE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "setRawCookie" -> {
                    val url = call.argument<String>("url")
                    val rawSetCookie = call.argument<String>("rawSetCookie")
                    if (url != null && rawSetCookie != null) {
                        onCookieThread {
                            try {
                                val cookieManager = WebCookieManager.getInstance()
                                cookieManager.setCookie(url, rawSetCookie) { success ->
                                    cookieManager.flush()
                                    mainHandler.post { result.success(success) }
                                }
                            } catch (e: Exception) {
                                Log.e("RawCookie", "setCookie failed: ${e.message}", e)
                                mainHandler.post { result.success(false) }
                            }
                        }
                    } else {
                        result.error("INVALID_ARGS", "url and rawSetCookie required", null)
                    }
                }

                // 暴力穷举删除指定 name 的所有变体
                // 依据 §3.3.2: Android 删除变体必须 Domain 属性精确匹配
                // 依据 §3.3.3: Android 无法精确枚举变体, 只能穷举候选组合
                //
                // 注意: CookieManager.setCookie(url, value, ValueCallback) 必须在
                // 带 Looper 的线程上调用 (否则抛 IllegalStateException), 因此整段
                // 调度 post 到 cookie HandlerThread (带 Looper 且不占平台主线程);
                // 同时用 AtomicInteger 计数代替 CountDownLatch, 避免 await 阻塞。
                "nukeAllVariants" -> {
                    val url = call.argument<String>("url")
                    val name = call.argument<String>("name")
                    val domainCandidates = call.argument<List<String?>>("domainCandidates")
                    val pathCandidates = call.argument<List<String>>("pathCandidates")
                    if (url != null && name != null && domainCandidates != null && pathCandidates != null) {
                        onCookieThread {
                            try {
                                val mgr = WebCookieManager.getInstance()
                                // 优先：GET_COOKIE_INFO 拿每条 cookie 的真实 domain/path 精确删，
                                // 与 countCookiesByName(getCookie) 对齐，杜绝"数得到删不掉"的残留循环。
                                // 旧 WebView(<105) 不支持时回退到穷举候选组合。
                                val targets = linkedSetOf<Pair<String?, String>>()
                                fun addDomainVariants(rawDomain: String?, path: String) {
                                    targets.add(Pair(null, path))
                                    val trimmed = rawDomain?.trim()
                                    if (!trimmed.isNullOrEmpty()) {
                                        val bare = trimmed.removePrefix(".")
                                        targets.add(Pair(trimmed, path))
                                        targets.add(Pair(bare, path))
                                        targets.add(Pair(".$bare", path))
                                    }
                                }
                                if (WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)) {
                                    for (line in CookieManagerCompat.getCookieInfo(mgr, url)) {
                                        val params = line.split(";")
                                        if (params.isEmpty()) continue
                                        val nv = params[0].split("=", limit = 2)
                                        if (nv[0].trim() != name) continue
                                        var domain: String? = null
                                        var path = "/"
                                        for (i in 1 until params.size) {
                                            val kv = params[i].split("=", limit = 2)
                                            val k = kv[0].trim()
                                            val v = if (kv.size > 1) kv[1].trim() else ""
                                            if (k.equals("Domain", ignoreCase = true)) {
                                                domain = v
                                            } else if (k.equals("Path", ignoreCase = true) && v.isNotEmpty()) {
                                                path = v
                                            }
                                        }
                                        addDomainVariants(domain, path)
                                    }
                                }
                                for (domain in domainCandidates) {
                                    for (path in pathCandidates) {
                                        addDomainVariants(domain, path)
                                    }
                                }
                                if (targets.isEmpty()) {
                                    mainHandler.post { result.success(0) }
                                    return@onCookieThread
                                }
                                // 删除写入的属性变体:覆盖 普通 / Secure / Secure;SameSite=None
                                // / Secure;SameSite=None;Partitioned。
                                // 仅带 Path/Domain 无法覆盖 cf_clearance 这种
                                // SameSite=None;Secure 的 cookie(覆盖判定不匹配 → 删不掉)。
                                // Partitioned(CHIPS) 副本存在独立分区 jar,删除头必须同带
                                // Secure+Partitioned 才能命中(Chromium 按 host key +
                                // partition key 匹配);App 内 WebView 顶级站点即 cookie
                                // 本域,分区键就是自身,故此删除头恰好落在正确分区。
                                fun deleteRawVariants(domain: String?, path: String): List<String> {
                                    val base = mutableListOf(
                                        "$name=",
                                        "Max-Age=0",
                                        "Expires=Thu, 01 Jan 1970 00:00:00 GMT",
                                        "Path=$path"
                                    )
                                    if (domain != null) base.add("Domain=$domain")
                                    val plain = base.joinToString("; ")
                                    return listOf(
                                        plain,
                                        "$plain; Secure",
                                        "$plain; Secure; SameSite=None",
                                        "$plain; Secure; SameSite=None; Partitioned"
                                    )
                                }
                                fun countName(): Int {
                                    val cs = mgr.getCookie(url) ?: ""
                                    return cs.split(";").count { entry ->
                                        val t = entry.trim()
                                        val i = t.indexOf('=')
                                        i > 0 && t.substring(0, i).trim() == name
                                    }
                                }
                                val deletedTotal = AtomicInteger(0)
                                // 同 (name,domain,path) 多份时,单次 setCookie 只覆盖一份,
                                // 需"删除→数→再删"多轮逐份清净,带硬上限防死循环。
                                val maxRounds = 5
                                fun runRound(round: Int, prevAfter: Int) {
                                    val raws = targets.flatMap { (domain, path) ->
                                        deleteRawVariants(domain, path)
                                    }
                                    val remaining = AtomicInteger(raws.size)
                                    for (raw in raws) {
                                        mgr.setCookie(url, raw) { success ->
                                            if (success == true) deletedTotal.incrementAndGet()
                                            if (remaining.decrementAndGet() == 0) {
                                                mgr.flush()
                                                val after = countName()
                                                Log.d(
                                                    "RawCookie",
                                                    "nukeAllVariants name=$name round=$round after=$after"
                                                )
                                                // after>0 但相比上轮没减少 → 删不动了(如 CHIPS 分区 cookie),
                                                // 提前停,别白跑剩余轮次。
                                                val stuck = round > 1 && after >= prevAfter
                                                if (after > 0 && round < maxRounds && !stuck) {
                                                    onCookieThread { runRound(round + 1, after) }
                                                } else {
                                                    mainHandler.post {
                                                        result.success(deletedTotal.get())
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                runRound(1, Int.MAX_VALUE)
                            } catch (e: Exception) {
                                Log.e("RawCookie", "nukeAllVariants failed: ${e.message}", e)
                                mainHandler.post { result.success(0) }
                            }
                        }
                    } else {
                        result.error("INVALID_ARGS", "url, name, domainCandidates, pathCandidates required", null)
                    }
                }

                // 精确删除指定 (name, domain, path) 的单条 cookie 变体
                // Android 上退化为单组合 nukeAllVariants
                "deleteExactCookie" -> {
                    val url = call.argument<String>("url")
                    val name = call.argument<String>("name")
                    val domain = call.argument<String>("domain")
                    val path = call.argument<String>("path")
                    if (url != null && name != null && path != null) {
                        onCookieThread {
                            try {
                                val mgr = WebCookieManager.getInstance()
                                val base = mutableListOf(
                                    "$name=",
                                    "Max-Age=0",
                                    "Expires=Thu, 01 Jan 1970 00:00:00 GMT",
                                    "Path=$path"
                                )
                                if (domain != null) base.add("Domain=$domain")
                                val plain = base.joinToString("; ")
                                // 带全属性变体,覆盖 Secure / SameSite=None;Secure /
                                // Partitioned(CHIPS 分区副本需 Secure+Partitioned 才能命中)。
                                val raws = listOf(
                                    plain,
                                    "$plain; Secure",
                                    "$plain; Secure; SameSite=None",
                                    "$plain; Secure; SameSite=None; Partitioned"
                                )
                                val remaining = AtomicInteger(raws.size)
                                val anySuccess = java.util.concurrent.atomic.AtomicBoolean(false)
                                for (raw in raws) {
                                    mgr.setCookie(url, raw) { success ->
                                        if (success == true) anySuccess.set(true)
                                        if (remaining.decrementAndGet() == 0) {
                                            mgr.flush()
                                            mainHandler.post { result.success(anySuccess.get()) }
                                        }
                                    }
                                }
                            } catch (e: Exception) {
                                Log.e("RawCookie", "deleteExactCookie failed: ${e.message}", e)
                                mainHandler.post { result.success(false) }
                            }
                        }
                    } else {
                        result.error("INVALID_ARGS", "url, name, path required", null)
                    }
                }

                // 读取指定 url 下所有 cookie 的完整信息
                // 新 WebView 通过 GET_COOKIE_INFO 拿 domain/path 等字段；
                // 旧 WebView 回退到 getCookie()，只能拿到 name + value。
                "getAllCookieInfos" -> {
                    val url = call.argument<String>("url")
                    if (url != null) {
                        onCookieThread {
                            try {
                                val mgr = WebCookieManager.getInstance()
                                fun parseCookieInfo(line: String): Map<String, Any?>? {
                                    val params = line.split(";")
                                    if (params.isEmpty()) return null
                                    val nv = params[0].split("=", limit = 2)
                                    val cookieName = nv[0].trim()
                                    if (cookieName.isEmpty()) return null

                                    var domain: String? = null
                                    var path: String? = null
                                    var isSecure: Boolean? = null
                                    var isHttpOnly: Boolean? = null
                                    var expiresMillis: Long? = null
                                    var sameSite: String? = null
                                    // GET_COOKIE_INFO 返回完整属性；缺少 Partitioned 即明确非分区。
                                    // 旧 WebView 的 name/value 回退仍不提供此字段。
                                    var isPartitioned = false

                                    fun parseExpires(value: String): Long? {
                                        val patterns = listOf(
                                            "EEE, dd MMM yyyy HH:mm:ss zzz",
                                            "EEE, dd-MMM-yyyy HH:mm:ss zzz"
                                        )
                                        for (pattern in patterns) {
                                            try {
                                                val format = java.text.SimpleDateFormat(
                                                    pattern,
                                                    java.util.Locale.US
                                                )
                                                format.timeZone = java.util.TimeZone.getTimeZone("GMT")
                                                return format.parse(value)?.time
                                            } catch (ignored: Exception) {
                                            }
                                        }
                                        return null
                                    }

                                    for (i in 1 until params.size) {
                                        val part = params[i].trim()
                                        if (part.isEmpty()) continue
                                        val kv = part.split("=", limit = 2)
                                        val key = kv[0].trim()
                                        val value = if (kv.size > 1) kv[1].trim() else ""
                                        when {
                                            key.equals("Domain", ignoreCase = true) -> domain = value
                                            key.equals("Path", ignoreCase = true) -> path = value
                                            key.equals("Secure", ignoreCase = true) -> isSecure = true
                                            key.equals("HttpOnly", ignoreCase = true) -> isHttpOnly = true
                                            key.equals("Expires", ignoreCase = true) -> expiresMillis = parseExpires(value)
                                            key.equals("SameSite", ignoreCase = true) -> sameSite = value
                                            key.equals("Partitioned", ignoreCase = true) -> isPartitioned = true
                                        }
                                    }

                                    // 诊断:cf_clearance 是否被 CF 设为 Partitioned(CHIPS)。
                                    // 只打属性,绝不打 value——cf_clearance 是有效凭证,不能进 logcat。
                                    if (cookieName == "cf_clearance") {
                                        Log.d(
                                            "RawCookie",
                                            "cf_clearance attrs: partitioned=$isPartitioned " +
                                                "secure=$isSecure samesite=$sameSite " +
                                                "domain=$domain path=$path"
                                        )
                                    }

                                    return mapOf<String, Any?>(
                                        "name" to cookieName,
                                        "value" to if (nv.size > 1) nv[1].trim() else "",
                                        "domain" to domain,
                                        "path" to path,
                                        "isSecure" to isSecure,
                                        "isHttpOnly" to isHttpOnly,
                                        "expiresMillis" to expiresMillis,
                                        "sameSite" to sameSite,
                                        "partitioned" to isPartitioned,
                                    )
                                }

                                val cookieString = mgr.getCookie(url) ?: ""
                                val infos = if (WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)) {
                                    CookieManagerCompat.getCookieInfo(mgr, url).mapNotNull { line ->
                                        parseCookieInfo(line)
                                    }
                                } else {
                                    cookieString.split(";").mapNotNull { entry ->
                                        val trimmed = entry.trim()
                                        if (trimmed.isEmpty()) return@mapNotNull null
                                        val eqIdx = trimmed.indexOf('=')
                                        if (eqIdx <= 0) return@mapNotNull null
                                        val cookieName = trimmed.substring(0, eqIdx).trim()
                                        val cookieValue = trimmed.substring(eqIdx + 1).trim()
                                        mapOf<String, Any?>(
                                            "name" to cookieName,
                                            "value" to cookieValue,
                                            "domain" to null,
                                            "path" to null,
                                            "isSecure" to null,
                                            "isHttpOnly" to null,
                                            "expiresMillis" to null,
                                            "sameSite" to null,
                                        )
                                    }
                                }
                                mainHandler.post { result.success(infos) }
                            } catch (e: Exception) {
                                Log.e("RawCookie", "getAllCookieInfos failed: ${e.message}", e)
                                mainHandler.post {
                                    result.success(emptyList<Map<String, Any?>>())
                                }
                            }
                        }
                    } else {
                        result.error("INVALID_ARGS", "url required", null)
                    }
                }

                // 统计指定 url 下 cookie name 的变体数
                // 基于 CookieManager.getCookie() 拼接字符串拆分计数
                "countCookiesByName" -> {
                    val url = call.argument<String>("url")
                    val name = call.argument<String>("name")
                    if (url != null && name != null) {
                        onCookieThread {
                            try {
                                val mgr = WebCookieManager.getInstance()
                                val cookieString = mgr.getCookie(url) ?: ""
                                val count = cookieString.split(";").count { entry ->
                                    val trimmed = entry.trim()
                                    val eqIdx = trimmed.indexOf('=')
                                    if (eqIdx <= 0) false
                                    else trimmed.substring(0, eqIdx).trim() == name
                                }
                                mainHandler.post { result.success(count) }
                            } catch (e: Exception) {
                                Log.e("RawCookie", "countCookiesByName failed: ${e.message}", e)
                                mainHandler.post { result.success(0) }
                            }
                        }
                    } else {
                        result.error("INVALID_ARGS", "url, name required", null)
                    }
                }

                else -> result.notImplemented()
            }
        }


        // WebAuthn/PassKey 支持通道
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WEBAUTHN_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "enableWebAuthentication" -> {
                    result.success(enableWebAuthenticationForAllWebViews())
                }
                else -> result.notImplemented()
            }
        }
    }

    // ======================== WebAuthn/PassKey ========================

    /**
     * 遍历 View 树找到所有 WebView 实例并启用 WebAuthn 支持。
     * 依赖 flutter_inappwebview 自带的 androidx.webkit 库。
     */
    private fun enableWebAuthenticationForAllWebViews(): Boolean {
        if (!WebViewFeature.isFeatureSupported(WebViewFeature.WEB_AUTHENTICATION)) {
            Log.w(TAG, "WebAuthn: 当前 WebView 版本不支持 WEB_AUTHENTICATION")
            return false
        }
        val webViews = mutableListOf<WebView>()
        findWebViews(window.decorView, webViews)
        for (wv in webViews) {
            WebSettingsCompat.setWebAuthenticationSupport(
                wv.settings,
                WebSettingsCompat.WEB_AUTHENTICATION_SUPPORT_FOR_BROWSER
            )
        }
        Log.i(TAG, "WebAuthn: 已为 ${webViews.size} 个 WebView 启用 PassKey 支持")
        return webViews.isNotEmpty()
    }

    private fun findWebViews(view: View, result: MutableList<WebView>) {
        if (view is WebView) {
            result.add(view)
        } else if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                findWebViews(view.getChildAt(i), result)
            }
        }
    }

    // ======================== 动态图标切换 ========================

    /**
     * 切换应用启动器图标。
     * @param iconName activity-alias 短名（如 "ModernIcon"），null 表示恢复经典图标（DefaultIcon）
     *
     * 注意：.MainActivity 永远保持 enabled，不参与切换，
     * 避免影响 adb / Flutter 工具链的直接启动。
     */
    private fun setAlternateIcon(iconName: String?) {
        val pm = packageManager
        val pkgName = packageName

        // 目标 alias：null → 经典图标
        val targetAlias = "$pkgName.${iconName ?: "DefaultIcon"}"

        val flags = PackageManager.GET_ACTIVITIES or PackageManager.GET_DISABLED_COMPONENTS
        val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getPackageInfo(pkgName, PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(pkgName, flags)
        }

        val activities = pkgInfo.activities ?: throw IllegalStateException("No activities found")

        // 先启用目标 alias，确保 app 始终可从启动器打开
        pm.setComponentEnabledSetting(
            ComponentName(pkgName, targetAlias),
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
            PackageManager.DONT_KILL_APP
        )

        // 禁用其他 alias（只操作 activity-alias，不碰 .MainActivity）
        for (info in activities) {
            if (info.targetActivity == null) continue  // 跳过主 Activity
            if (info.name == targetAlias) continue      // 跳过目标

            pm.setComponentEnabledSetting(
                ComponentName(pkgName, info.name),
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP
            )
        }

        Log.d("AppIcon", "图标已切换: ${iconName ?: "DefaultIcon"}")
        syncSplashScreenTheme(iconName)
    }

    /** 当前启用的图标 alias 短名，经典图标返回 null（与 [setAlternateIcon] 入参同语义）。 */
    private fun currentIconAlias(): String? {
        val state = packageManager.getComponentEnabledSetting(
            ComponentName(packageName, "$packageName.ModernIcon")
        )
        return if (state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) "ModernIcon" else null
    }

    /**
     * 按图标登记下次冷启动使用的启动屏主题（Android 13+，系统持久化）。
     *
     * activity-alias 不能单独指定 theme，静态 LaunchTheme 只能显示系统默认的
     * 启动器图标；登记后启动屏改用与 Flutter 启动页等大同位的 logo，
     * 首帧接管时无跳变。Android 12 及以下保持系统默认表现。
     */
    private fun syncSplashScreenTheme(iconName: String? = currentIconAlias()) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val theme = if (iconName == "ModernIcon") {
            R.style.SplashTheme_Modern
        } else {
            R.style.SplashTheme_Classic
        }
        try {
            splashScreen.setSplashScreenTheme(theme)
            // 记下已登记：下次启动原生屏会播放描线，Flutter 据此从完整 logo 接手
            getSharedPreferences(SPLASH_PREFS_FILE, MODE_PRIVATE).edit()
                .putString(SPLASH_REGISTERED_KEY, if (theme == R.style.SplashTheme_Modern) "modern" else "classic")
                .apply()
        } catch (e: Exception) {
            Log.w("AppIcon", "登记启动屏主题失败: ${e.message}")
        }
    }

    // ======================== 应用链接解析与启动 ========================

    /**
     * 解析应用链接，获取目标应用的名称和图标。
     * 优先级：
     *   1. intent 中自带 package → 直接通过包名查找
     *   2. queryIntentActivities (MATCH_DEFAULT_ONLY)
     *   3. queryIntentActivities (flag = 0，不限 DEFAULT)
     */
    private fun resolveAppLink(url: String): Map<String, Any?> {
        Log.d(TAG, "resolveAppLink: $url")
        try {
            val intent = parseAppLinkIntent(url)
            if (intent == null) {
                Log.w(TAG, "parseAppLinkIntent returned null")
                return mapOf("canResolve" to false)
            }

            // 路径 1: intent 自带 package 参数 → 直接查包名
            val targetPackage = intent.`package`
            if (targetPackage != null && targetPackage != packageName) {
                Log.d(TAG, "Intent has package: $targetPackage, trying direct lookup")
                val info = getAppInfoByPackage(targetPackage)
                if (info != null) return info
            }

            // 路径 2: queryIntentActivities + MATCH_DEFAULT_ONLY
            val target = findTargetActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
            if (target != null) return target

            // 路径 3: queryIntentActivities 无 flag 限制
            val targetFallback = findTargetActivity(intent, 0)
            if (targetFallback != null) return targetFallback

            Log.d(TAG, "No matching activity found")
            return mapOf("canResolve" to false)
        } catch (e: Exception) {
            Log.e(TAG, "resolveAppLink error", e)
            return mapOf("canResolve" to false)
        }
    }

    /** 通过包名直接获取应用信息 */
    private fun getAppInfoByPackage(pkgName: String): Map<String, Any?>? {
        return try {
            val appInfo = getAppInfo(pkgName)
            val appName = packageManager.getApplicationLabel(appInfo).toString()
            val iconBytes = drawableToBytes(packageManager.getApplicationIcon(appInfo))
            Log.d(TAG, "Direct lookup success: $appName ($pkgName), icon ${iconBytes.size} bytes")
            mapOf(
                "canResolve" to true,
                "appName" to appName,
                "packageName" to pkgName,
                "appIcon" to iconBytes
            )
        } catch (e: PackageManager.NameNotFoundException) {
            Log.d(TAG, "Package not found: $pkgName")
            null
        } catch (e: Exception) {
            Log.w(TAG, "getAppInfoByPackage error for $pkgName", e)
            null
        }
    }

    /** 通过 queryIntentActivities 查找目标 Activity 并获取应用信息 */
    private fun findTargetActivity(intent: Intent, flags: Int): Map<String, Any?>? {
        val activities: List<ResolveInfo> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.queryIntentActivities(
                intent,
                PackageManager.ResolveInfoFlags.of(flags.toLong())
            )
        } else {
            @Suppress("DEPRECATION")
            packageManager.queryIntentActivities(intent, flags)
        }

        Log.d(TAG, "queryIntentActivities (flags=$flags): ${activities.size} results → " +
            activities.joinToString { it.activityInfo.packageName })

        val target = activities.firstOrNull {
            it.activityInfo.packageName != packageName &&
            it.activityInfo.packageName != "android"
        } ?: return null

        return getAppInfoByPackage(target.activityInfo.packageName)
    }

    /**
     * 启动应用链接。
     * 支持 intent:// URL，并在失败时尝试 fallback URL 或 Play 商店。
     */
    private fun launchAppLink(url: String): Boolean {
        try {
            val intent = parseAppLinkIntent(url) ?: return false
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            return true
        } catch (e: ActivityNotFoundException) {
            // intent:// URL 启动失败，尝试 fallback
            if (url.startsWith("intent://") || url.startsWith("intent:")) {
                return handleIntentFallback(url)
            }
            return false
        } catch (e: Exception) {
            e.printStackTrace()
            return false
        }
    }

    /** Android 12+ 直达链接关联页；旧版或未提供该页的系统回退应用详情。 */
    private fun openDefaultLinkSettings(): Boolean {
        val packageUri = Uri.fromParts("package", packageName, null)
        val actions = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                add(Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS)
            }
            add(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
        }
        for (action in actions) {
            try {
                startActivity(Intent(action, packageUri))
                return true
            } catch (_: ActivityNotFoundException) {
                // 部分厂商 ROM 未实现专用页面，继续尝试应用详情页。
            } catch (e: SecurityException) {
                Log.w(TAG, "Cannot open link settings: $action", e)
            }
        }
        return false
    }

    /** 解析 URL 为 Intent */
    private fun parseAppLinkIntent(url: String): Intent? {
        return try {
            if (url.startsWith("intent://") || url.startsWith("intent:")) {
                Intent.parseUri(url, Intent.URI_INTENT_SCHEME)
            } else {
                Intent(Intent.ACTION_VIEW, Uri.parse(url))
            }
        } catch (e: Exception) {
            Log.w(TAG, "parseAppLinkIntent failed for $url", e)
            null
        }
    }

    /** 获取 ApplicationInfo（兼容 API 33+） */
    private fun getAppInfo(packageName: String): android.content.pm.ApplicationInfo {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            this.packageManager.getApplicationInfo(
                packageName,
                PackageManager.ApplicationInfoFlags.of(0)
            )
        } else {
            @Suppress("DEPRECATION")
            this.packageManager.getApplicationInfo(packageName, 0)
        }
    }

    /** 将 Drawable 转为 PNG 字节数组 */
    private fun drawableToBytes(drawable: Drawable): ByteArray {
        // 用 drawable 自身尺寸，但限制在合理范围
        val w = drawable.intrinsicWidth.coerceIn(1, 256)
        val h = drawable.intrinsicHeight.coerceIn(1, 256)
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, w, h)
        drawable.draw(canvas)

        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
        val bytes = stream.toByteArray()
        bitmap.recycle()
        return bytes
    }

    /** 处理 intent:// 的 fallback：browser_fallback_url → Play 商店 */
    private fun handleIntentFallback(url: String): Boolean {
        try {
            val parsed = Intent.parseUri(url, Intent.URI_INTENT_SCHEME)

            // 1. 尝试 fallback URL
            val fallbackUrl = parsed.getStringExtra("browser_fallback_url")
            if (fallbackUrl != null) {
                val fallbackIntent = Intent(Intent.ACTION_VIEW, Uri.parse(fallbackUrl))
                fallbackIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(fallbackIntent)
                return true
            }

            // 2. 尝试 Play 商店
            val pkg = parsed.`package`
            if (pkg != null) {
                val marketIntent = Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$pkg"))
                marketIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(marketIntent)
                return true
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
        return false
    }

    // ======================== 外部浏览器 ========================

    private fun openInExternalBrowser(url: String): Boolean {
        return try {
            // 使用一个通用的 HTTPS URL 来查询默认浏览器
            val browserIntent = Intent(Intent.ACTION_VIEW, Uri.parse("https://example.com"))
            browserIntent.addCategory(Intent.CATEGORY_BROWSABLE)

            // 获取默认浏览器
            val defaultBrowser: ResolveInfo? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.resolveActivity(
                    browserIntent,
                    PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong())
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.resolveActivity(browserIntent, PackageManager.MATCH_DEFAULT_ONLY)
            }

            val targetIntent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
            targetIntent.addCategory(Intent.CATEGORY_BROWSABLE)
            targetIntent.flags = Intent.FLAG_ACTIVITY_NEW_TASK

            if (defaultBrowser != null && defaultBrowser.activityInfo.packageName != packageName) {
                // 使用默认浏览器打开
                targetIntent.setPackage(defaultBrowser.activityInfo.packageName)
                startActivity(targetIntent)
                true
            } else {
                // 默认浏览器是自己或未找到，查找其他浏览器
                val resolveInfoList: List<ResolveInfo> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    packageManager.queryIntentActivities(
                        browserIntent,
                        PackageManager.ResolveInfoFlags.of(0)
                    )
                } else {
                    @Suppress("DEPRECATION")
                    packageManager.queryIntentActivities(browserIntent, 0)
                }

                val otherBrowsers = resolveInfoList.filter {
                    it.activityInfo.packageName != packageName
                }

                if (otherBrowsers.isNotEmpty()) {
                    // 使用第一个可用的浏览器
                    targetIntent.setPackage(otherBrowsers[0].activityInfo.packageName)
                    startActivity(targetIntent)
                    true
                } else {
                    // 没有其他浏览器，无法打开
                    false
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
            false
        }
    }
}
