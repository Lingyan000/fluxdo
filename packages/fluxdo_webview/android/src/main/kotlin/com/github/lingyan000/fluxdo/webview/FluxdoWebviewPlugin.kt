package com.github.lingyan000.fluxdo.webview

import android.app.Activity
import android.content.Context
import android.content.MutableContextWrapper
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.view.View
import android.view.ViewGroup
import android.webkit.WebSettings
import android.webkit.WebView
import android.widget.FrameLayout
import androidx.webkit.WebViewCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

internal typealias Args = Map<*, *>
internal typealias Reply = MethodChannel.Result
internal fun Args.flag(key: String) = get(key) == true
internal fun Args.number(key: String) = (get(key) as? Number)?.toDouble() ?: 0.0
internal fun Reply.failed(e: Exception) = error("webview", e.message, null)
internal val main = Handler(Looper.getMainLooper())

class FluxdoWebviewPlugin : FlutterPlugin, ActivityAware {
    private lateinit var channel: MethodChannel
    private lateinit var messenger: BinaryMessenger
    private lateinit var app: Context
    private var binding: ActivityPluginBinding? = null
    internal val activity: Activity? get() = binding?.activity
    private val pages = mutableMapOf<Int, BrowserPage>()
    private val popups = mutableMapOf<Int, Pair<Int, Message>>()
    private var nextWindow = 0
    internal val picker = WebViewFileChooser { activity }

    // 仅向宿主应用提供它所在引擎中的实例，供安全区使用。
    fun webView(id: String?): FluxWebView? = id?.toIntOrNull()?.let { pages[it]?.view }

    override fun onAttachedToEngine(engine: FlutterPlugin.FlutterPluginBinding) {
        messenger = engine.binaryMessenger
        app = engine.applicationContext
        channel = MethodChannel(messenger, "fluxdo/webview")
        channel.setMethodCallHandler(::handle)
        engine.platformViewRegistry.registerViewFactory(
            "fluxdo/webview", object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
                    val host = FrameLayout(context)
                    val view = pages[args as Int]?.view
                    if (view != null) {
                        (view.parent as? ViewGroup)?.removeView(view)
                        host.addView(view, -1, -1)
                    }
                    return object : PlatformView {
                        override fun getView(): View = host
                        override fun dispose() { host.removeAllViews() }
                    }
                }
            }
        )
    }

    private fun handle(call: MethodCall, reply: Reply) {
        try {
            when (call.method) {
                "create" -> {
                    val args = call.arguments as Args
                    val id = args["id"] as Int
                    check(id !in pages)
                    val page = BrowserPage(id, this, messenger, MutableContextWrapper(activity ?: app))
                    try {
                        page.configure(args)
                        pages[id] = page
                        reply.success(0)
                    } catch (e: Exception) {
                        page.close()
                        throw e
                    }
                }
                "close" -> {
                    pages[call.arguments as Int]?.close()
                    reply.success(null)
                }
                "debug" -> {
                    WebView.setWebContentsDebuggingEnabled(call.arguments == true)
                    reply.success(null)
                }
                "version" -> reply.success(WebViewCompat.getCurrentWebViewPackage(app)?.versionName)
                "userAgent" -> reply.success(WebSettings.getDefaultUserAgent(app))
                else -> Storage.handle(call, reply)
            }
        } catch (e: Exception) {
            reply.failed(e)
        }
    }

    internal fun popup(owner: Int, message: Message): Int {
        val id = ++nextWindow
        popups[id] = owner to message
        main.postAtTime({ adopt(id, null) }, message, android.os.SystemClock.uptimeMillis() + 30000)
        return id
    }

    internal fun adopt(id: Int, view: WebView?) {
        val message = popups.remove(id)?.second ?: return
        main.removeCallbacksAndMessages(message)
        (message.obj as WebView.WebViewTransport).webView = view
        message.sendToTarget()
    }

    internal fun cancel(owner: Int) {
        pages.remove(owner)
        picker.close(owner)
        popups.filterValues { it.first == owner }.keys.forEach { adopt(it, null) }
    }

    override fun onDetachedFromEngine(engine: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        pages.values.toList().forEach { it.close() }
        onDetachedFromActivity()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        binding.addActivityResultListener(picker)
        binding.addRequestPermissionsResultListener(picker)
        pages.values.forEach { it.attachActivity() }
    }

    override fun onDetachedFromActivity() {
        onDetachedFromActivityForConfigChanges()
        picker.cancel()
    }

    override fun onDetachedFromActivityForConfigChanges() {
        binding?.removeActivityResultListener(picker)
        binding?.removeRequestPermissionsResultListener(picker)
        binding = null
        pages.values.forEach { it.detachActivity() }
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)
}
