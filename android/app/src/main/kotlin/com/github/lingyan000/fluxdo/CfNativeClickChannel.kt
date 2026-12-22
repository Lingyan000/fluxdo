package com.github.lingyan000.fluxdo

import android.os.SystemClock
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 验证页替用户点 Turnstile 勾选框（设置里「自动点击验证勾选框」，默认关闭）：
 * 往 Dart 指定的那个 WebView（按 platform view id）送一次点按。
 *
 * - 只认 Dart 传来的 platform view id；这个 id 下找不到、或找到不止一个 WebView 就不点，
 *   绝不退到别的 WebView 上。
 * - 触摸直接派发给目标 WebView，不经过 Flutter 的命中测试：验证页在屏幕外或被 Flutter
 *   的加载界面盖着时也能送达，也不会落到 App 的其他界面上。
 * - 返回 `{ok: true}` 只表示 down / move / up 已全部送进目标 WebView；点没点中由 Dart 侧
 *   看 Turnstile 的 `interactiveEnd` 反馈判断。
 */
class CfNativeClickChannel(private val engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "tap") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val viewId = (call.argument<Any>("viewId") as? Number)?.toInt()
            val nx = (call.argument<Any>("nx") as? Number)?.toDouble()
            val ny = (call.argument<Any>("ny") as? Number)?.toDouble()
            if (viewId == null || nx == null || ny == null ||
                nx !in 0.0..1.0 || ny !in 0.0..1.0
            ) {
                result.success(failure("bad_args"))
                return@setMethodCallHandler
            }
            try {
                val platformView = engine.platformViewsControllerDelegator.getPlatformViewById(viewId)
                val webView = findSingleWebView(platformView)
                if (webView == null) {
                    Log.w(TAG, "viewId=$viewId 下没有唯一的 WebView，不点")
                    result.success(failure("view_not_found"))
                    return@setMethodCallHandler
                }
                tap(webView, nx, ny) { outcome -> result.success(outcome) }
            } catch (e: Exception) {
                Log.w(TAG, "查找目标 WebView 失败: ${e.message}")
                result.success(failure("exception"))
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    private fun failure(reason: String) = mapOf("ok" to false, "reason" to reason)

    /** platform view 本身是 WebView，或其子树里恰好只有一个 WebView（如下拉刷新外壳） */
    private fun findSingleWebView(root: View?): WebView? {
        val found = mutableListOf<WebView>()
        collectWebViews(root, found)
        return found.singleOrNull()
    }

    private fun collectWebViews(view: View?, out: MutableList<WebView>) {
        when (view) {
            is WebView -> out.add(view)
            is ViewGroup -> for (index in 0 until view.childCount) {
                collectWebViews(view.getChildAt(index), out)
            }
        }
    }

    private fun tap(webView: WebView, nx: Double, ny: Double, done: (Map<String, Any>) -> Unit) {
        val width = webView.width
        val height = webView.height
        if (width <= 0 || height <= 0 || !webView.isAttachedToWindow) {
            done(failure("view_not_laid_out"))
            return
        }
        val x = (nx * width).toFloat()
        val y = (ny * height).toFloat()
        val downTime = SystemClock.uptimeMillis()
        // 手指在屏幕上会有一点点漂移
        val driftX = 0.6f
        val driftY = 0.4f

        // 后两段在 postDelayed 里跑，异常不能漏出去，否则 Dart 侧永远等不到回复
        fun send(action: Int, px: Float, py: Float): Boolean {
            if (!webView.isAttachedToWindow) return false
            val event = fingerEvent(downTime, SystemClock.uptimeMillis(), action, px, py)
            return try {
                webView.dispatchTouchEvent(event)
                true
            } catch (e: Exception) {
                Log.w(TAG, "dispatchTouchEvent 失败: ${e.message}")
                false
            } finally {
                event.recycle()
            }
        }

        if (!send(MotionEvent.ACTION_DOWN, x, y)) {
            done(failure("detached"))
            return
        }
        webView.postDelayed({
            if (!send(MotionEvent.ACTION_MOVE, x + driftX, y + driftY)) {
                done(failure("detached"))
                return@postDelayed
            }
            webView.postDelayed({
                if (!send(MotionEvent.ACTION_UP, x + driftX, y + driftY)) {
                    done(failure("detached"))
                    return@postDelayed
                }
                Log.i(TAG, "已送出点按 (${x.toInt()}, ${y.toInt()}) size=${width}x$height")
                done(mapOf("ok" to true))
            }, UP_DELAY_MS - MOVE_DELAY_MS)
        }, MOVE_DELAY_MS)
    }

    /**
     * 按一次真实手指点按的样子构造事件：手指工具类型、压力与接触面积、来自触摸屏设备，
     * 按下后有极小位移再抬起。
     *
     * 这些特征不能省：只送裸的按下 / 抬起（压力 1、接触面积 0、设备 id 0）时勾选框
     * 能点中、控件也会提交，但 Cloudflare 不认，反复重发挑战直到显示 Stuck looping
     * （2026-12，Android 模拟器，linux.do 真实挑战实测）。
     */
    private fun fingerEvent(
        downTime: Long,
        eventTime: Long,
        action: Int,
        x: Float,
        y: Float,
    ): MotionEvent {
        val properties = MotionEvent.PointerProperties().apply {
            id = 0
            toolType = MotionEvent.TOOL_TYPE_FINGER
        }
        val coords = MotionEvent.PointerCoords().apply {
            this.x = x
            this.y = y
            pressure = if (action == MotionEvent.ACTION_UP) 0f else 0.65f
            size = 0.08f
            touchMajor = 18f
            touchMinor = 16f
        }
        return MotionEvent.obtain(
            downTime,
            eventTime,
            action,
            1,
            arrayOf(properties),
            arrayOf(coords),
            0,
            0,
            1f,
            1f,
            touchscreenDeviceId(),
            0,
            InputDevice.SOURCE_TOUCHSCREEN,
            0,
        )
    }

    private fun touchscreenDeviceId(): Int =
        InputDevice.getDeviceIds().firstOrNull { id ->
            InputDevice.getDevice(id)?.supportsSource(InputDevice.SOURCE_TOUCHSCREEN) == true
        } ?: 0

    private companion object {
        const val TAG = "CfNativeClick"
        const val CHANNEL = "com.fluxdo/cf_native_click"
        const val MOVE_DELAY_MS = 24L
        const val UP_DELAY_MS = 86L
    }
}
