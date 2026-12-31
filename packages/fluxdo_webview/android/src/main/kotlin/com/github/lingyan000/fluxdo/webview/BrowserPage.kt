package com.github.lingyan000.fluxdo.webview

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.os.Message
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebView
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal fun worker() = ThreadPoolExecutor(0, 1, 20, TimeUnit.SECONDS, LinkedBlockingQueue())

class FluxWebView(context: Context) : WebView(context) {
    internal var frameRevision = 0L
        private set

    // 只给正在取样的嵌入网页发送通知。静止时不轮询，连续播放合并为
    // 最多每半秒一次，最后一帧也会送达。回调本身不请求网页重绘。
    private var scheduled = false
    private var lastNotification = 0L
    private val notifyFrame = Runnable {
        scheduled = false
        if (isShown && !isInFullscreen) {
            lastNotification = SystemClock.uptimeMillis()
            frameChanged?.invoke()
        }
    }
    internal var frameChanged: (() -> Unit)? = null
        set(value) {
            field = value
            if (value == null && scheduled) {
                main.removeCallbacks(notifyFrame)
                scheduled = false
            }
        }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        // 原尺寸软件截图也会进这里，不能把它当作网页产生了新画面。
        if (!canvas.isHardwareAccelerated) return
        frameRevision++
        if (frameChanged != null && !scheduled) {
            scheduled = true
            main.postAtTime(notifyFrame, maxOf(SystemClock.uptimeMillis() + 32, lastNotification + 500))
        }
    }

    private var restore: (() -> Unit)? = null
    val isInFullscreen get() = restore != null

    // HCPP 的遮挡检测观察窗口内容区。播放器须作为 Flutter 宿主的同层不透明视图。
    @Suppress("DEPRECATION")
    fun showFullscreen(activity: Activity?, player: View, callback: WebChromeClient.CustomViewCallback): Boolean {
        val root = activity?.findViewById<ViewGroup>(android.R.id.content) ?: return false
        if (isInFullscreen || player.parent != null) return false
        val window = activity.window
        val flag = WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        val previous = window.attributes.flags and flag
        val bars = root.systemUiVisibility
        player.setBackgroundColor(Color.BLACK)
        root.addView(player, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
        window.addFlags(flag)
        root.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
            View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
            View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
            View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
        restore = {
            root.removeView(player)
            root.systemUiVisibility = bars
            window.setFlags(previous, flag)
            callback.onCustomViewHidden()
        }
        return true
    }

    fun hideFullscreen(): Boolean {
        val action = restore ?: return false
        restore = null
        action()
        return true
    }
}

internal class BrowserPage(
    private val id: Int,
    private val plugin: FluxdoWebviewPlugin,
    messenger: BinaryMessenger,
    val context: MutableContextWrapper
) {
    val view = FluxWebView(context)
    private val surface = WebViewCapture(view)
    private val channel = MethodChannel(messenger, "fluxdo/webview/$id")
    val bridge = PageBridge(this)
    private val decisions = mutableSetOf<Decision>()
    private var headless = false
    @Volatile var closed = false
        private set

    @SuppressLint("SetJavaScriptEnabled")
    fun configure(args: Args) {
        val options = args["options"] as Args
        headless = args.flag("headless")
        with(view.settings) {
            javaScriptEnabled = options.flag("javascript")
            domStorageEnabled = true
            allowFileAccess = false
            javaScriptCanOpenWindowsAutomatically = options.flag("scriptWindows")
            setSupportMultipleWindows(options.flag("windows") || options.flag("popup"))
            setSupportZoom(options.flag("zoom"))
            builtInZoomControls = options.flag("zoom")
            displayZoomControls = false
            blockNetworkImage = options.flag("blockImages")
            mediaPlaybackRequiresUserGesture = options.flag("mediaGesture")
            if (options.flag("mixedContent")) mixedContentMode = WebSettings.MIXED_CONTENT_ALWAYS_ALLOW
            cacheMode = when {
                !options.flag("cache") -> WebSettings.LOAD_NO_CACHE
                options.flag("preferCache") -> WebSettings.LOAD_CACHE_ELSE_NETWORK
                else -> WebSettings.LOAD_DEFAULT
            }
            (options["userAgent"] as? String)?.let { userAgentString = it }
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, options.flag("thirdPartyCookies"))
        if (options.flag("transparent")) view.setBackgroundColor(Color.TRANSPARENT)
        if (options.flag("noMenu")) view.setOnLongClickListener { true }
        if (options.flag("noOverscroll")) view.overScrollMode = View.OVER_SCROLL_NEVER
        view.isVerticalScrollBarEnabled = options.flag("scrollbarY")
        view.isHorizontalScrollBarEnabled = options.flag("scrollbarX")
        view.webViewClient = Navigation(this, options)
        view.webChromeClient = Chrome(options)
        view.setFindListener { index, count, done ->
            emit("found", mapOf("index" to index, "count" to count, "done" to done))
        }
        if (options.flag("scroll")) view.setOnScrollChangeListener { _, x, y, _, _ ->
            emit("scroll", mapOf("x" to x, "y" to y))
        }
        if (options.flag("download")) view.setDownloadListener { url, _, disposition, mime, length ->
            emit("download", mapOf("url" to url, "mimeType" to mime, "length" to length,
                "filename" to URLUtil.guessFileName(url, disposition, mime)))
        }
        if (options.flag("javascript")) bridge.install(args["scripts"] as List<*>)
        channel.setMethodCallHandler(::handle)
        attachActivity()
    }

    fun attachActivity() {
        context.baseContext = plugin.activity ?: context.applicationContext
        if (headless && view.parent == null) {
            view.visibility = View.INVISIBLE
            plugin.activity?.findViewById<ViewGroup>(android.R.id.content)?.addView(view, 0,
                ViewGroup.LayoutParams(-1, -1))
        }
    }

    fun detachActivity() {
        exitFullscreen()
        if (headless) (view.parent as? ViewGroup)?.removeView(view)
        context.baseContext = context.applicationContext
    }

    fun emit(method: String, value: Any? = null) {
        if (!closed) channel.invokeMethod(method, value)
    }

    // 在请求发起时登记未决回调。页面关闭、平台报错和超时共用同一个完成出口。
    private class Decision(
        private val pending: MutableSet<Decision>,
        private var callback: ((Any?) -> Unit)?
    ) : Reply, Runnable {
        override fun run() = success(null)
        override fun error(code: String, message: String?, details: Any?) = run()
        override fun notImplemented() = run()
        override fun success(result: Any?) {
            val complete = callback ?: return
            callback = null
            pending.remove(this)
            main.removeCallbacks(this)
            complete(result)
        }
    }

    fun decide(method: String, args: Args, timeout: Long = 15000, complete: (Any?) -> Unit) {
        if (closed) return complete(null)
        val decision = Decision(decisions, complete)
        decisions.add(decision)
        main.postDelayed(decision, timeout)
        channel.invokeMethod(method, args, decision)
    }

    @Suppress("UNCHECKED_CAST")
    private fun handle(call: MethodCall, reply: Reply) {
        if (closed) return reply.success(null)
        val arg = call.arguments
        try {
            when (call.method) {
                "adopt" -> plugin.adopt(arg as Int, view)
                "active" -> {
                    if (arg != true) {
                        exitFullscreen()
                        plugin.picker.cancel(id)
                    }
                    view.visibility = if (arg == true) View.VISIBLE else View.INVISIBLE
                }
                "pause" -> {
                    if (arg == true) view.onPause() else view.onResume()
                }
                "url" -> return reply.success(view.url)
                "title" -> return reply.success(view.title)
                "userAgent" -> return reply.success(view.settings.userAgentString)
                "progress" -> return reply.success(view.progress)
                "frameRevision" -> return reply.success(
                    view.frameRevision.takeIf { view.isHardwareAccelerated && it > 0 })
                "watchFrames" -> view.frameChanged = if (arg == true) {
                    { emit("frameChanged") }
                } else null
                "canBack" -> return reply.success(view.canGoBack())
                "canForward" -> return reply.success(view.canGoForward())
                "back" -> view.goBack()
                "forward" -> view.goForward()
                "navigationHistory" -> {
                    val history = view.copyBackForwardList()
                    val current = history.currentIndex
                    val indices = if (arg == true) (current + 1) until history.size else (current - 1) downTo 0
                    return reply.success(indices.mapNotNull { index ->
                        val item = history.getItemAtIndex(index) ?: return@mapNotNull null
                        mapOf("offset" to index - current, "url" to item.url, "title" to item.title.orEmpty())
                    })
                }
                "goToHistoryEntry" -> {
                    val args = arg as Map<*, *>
                    val offset = args["offset"] as Int
                    val history = view.copyBackForwardList()
                    val index = history.currentIndex + offset
                    if (offset == 0 || index !in 0 until history.size ||
                        history.getItemAtIndex(index)?.url != args["url"]) return reply.success(false)
                    view.goBackOrForward(offset)
                    return reply.success(true)
                }
                "reload" -> view.reload()
                "stop" -> view.stopLoading()
                "eval" -> return view.evaluateJavascript(arg as String) { reply.success(it) }
                "loadUrl" -> {
                    arg as Args
                    val url = arg["url"] as String
                    val body = arg["body"] as? ByteArray
                    if (body == null) view.loadUrl(url, (arg["headers"] as? Map<String, String>).orEmpty())
                    else view.postUrl(url, body)
                }
                "loadData" -> {
                    arg as Args
                    // 没有历史地址时 Chromium 的 getUrl 会回报 about:blank，导致顶层消息缺少请求地址。
                    val base = arg["baseUrl"] as String?
                    view.loadDataWithBaseURL(base, arg["data"] as String, arg["mimeType"] as String,
                        arg["encoding"] as String, (arg["historyUrl"] as? String) ?: base)
                }
                "pixels", "screenshot" -> return surface.capture(
                    arg as Args, reply, raw = call.method == "pixels", window = plugin.activity?.window)
                "createPort" -> return reply.success(bridge.createPort(arg as String))
                "port" -> bridge.port(arg as Args)
                "find" -> view.findAllAsync(arg as String)
                "findNext" -> view.findNext(arg == true)
                "clearFind" -> view.clearMatches()
                else -> return reply.notImplemented()
            }
            reply.success(null)
        } catch (e: Exception) {
            reply.failed(e)
        }
    }

    private inner class Chrome(private val options: Args) : WebChromeClient() {
        override fun onProgressChanged(view: WebView, progress: Int) = emit("progress", progress)
        override fun onReceivedTitle(view: WebView, title: String?) = emit("title", title)
        override fun onCloseWindow(window: WebView) = emit("closed")

        override fun onCreateWindow(view: WebView, dialog: Boolean, gesture: Boolean, result: Message): Boolean {
            if (!options.flag("popup") || closed) return false
            val window = plugin.popup(id, result)
            decide("popup", mapOf("windowId" to window, "gesture" to gesture,
                "url" to view.hitTestResult.extra)) {
                if (it != true) plugin.adopt(window, null)
            }
            return true
        }

        override fun onShowFileChooser(view: WebView, callback: ValueCallback<Array<Uri>>,
            params: FileChooserParams) = !closed && !headless && view.isShown &&
            plugin.picker.choose(id, params, callback)

        override fun onShowCustomView(content: View, callback: CustomViewCallback) {
            if (!closed && view.showFullscreen(plugin.activity, content, callback)) emit("fullscreen", true)
            else callback.onCustomViewHidden()
        }
        override fun onHideCustomView() = exitFullscreen()
    }

    private fun exitFullscreen() {
        if (view.hideFullscreen()) emit("fullscreen", false)
    }

    fun close(crashed: Boolean = false) {
        if (closed) return
        closed = true
        view.frameChanged = null
        channel.setMethodCallHandler(null)
        decisions.toList().forEach { it.run() }
        plugin.cancel(id)
        exitFullscreen()
        (view.parent as? ViewGroup)?.removeView(view)
        bridge.close(crashed)
        if (!crashed) {
            view.stopLoading()
            view.webChromeClient = null
            view.webViewClient = android.webkit.WebViewClient()
            view.setDownloadListener(null)
            view.setOnScrollChangeListener(null as View.OnScrollChangeListener?)
        }
        view.destroy()
        context.baseContext = context.applicationContext
    }
}
