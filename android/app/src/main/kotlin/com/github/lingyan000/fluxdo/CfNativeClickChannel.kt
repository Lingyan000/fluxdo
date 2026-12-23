package com.github.lingyan000.fluxdo

import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.InputDevice
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.webkit.WebView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.sin
import kotlin.random.Random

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

    private fun isImeVisible(view: View): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true
        }
        return false
    }

    private fun tap(webView: WebView, nx: Double, ny: Double, done: (Map<String, Any>) -> Unit) {
        val width = webView.width
        val height = webView.height
        if (width <= 0 || height <= 0 || !webView.isAttachedToWindow) {
            done(failure("view_not_laid_out"))
            return
        }
        // 未弹出软键盘且窗口拥有焦点时，让目标 WebView 获取焦点
        if (!isImeVisible(webView) &&
            webView.hasWindowFocus() &&
            !webView.isFocused &&
            webView.isFocusableInTouchMode
        ) {
            webView.requestFocus()
        }

        val location = IntArray(2)
        webView.getLocationOnScreen(location)
        val originX = location[0].toFloat()
        val originY = location[1].toFloat()

        val random = Random.Default
        val maxX = width.toFloat()
        val maxY = height.toFloat()
        val x = (nx * width).toFloat().coerceIn(0f, maxX)
        val y = (ny * height).toFloat().coerceIn(0f, maxY)
        val downTime = SystemClock.uptimeMillis()
        val deviceId = touchscreenDeviceId()

        // 模拟真实手指按压：随机按压时长、多帧连续微幅位移与自然波动的压力/接触面积
        val pressDurationMs = random.nextLong(MIN_PRESS_MS, MAX_PRESS_MS + 1)
        val moveSteps = random.nextInt(MIN_MOVE_STEPS, MAX_MOVE_STEPS + 1)
        val totalDriftX = (random.nextFloat() * 2f - 1f) * MAX_DRIFT_PX
        val totalDriftY = (random.nextFloat() * 2f - 1f) * MAX_DRIFT_PX
        val basePressure = 0.52f + random.nextFloat() * 0.24f
        val baseMajor = 15f + random.nextFloat() * 7f
        val baseMinor = baseMajor * (0.82f + random.nextFloat() * 0.14f)

        val steps = ArrayList<TouchStep>(moveSteps + 1)
        var elapsedMs = 0L
        var lastX = x
        var lastY = y
        val stepInterval = max(8L, pressDurationMs / (moveSteps + 1))
        for (i in 1..moveSteps) {
            val jitterDelay = random.nextLong(-2L, 3L)
            val delay = max(8L, stepInterval + jitterDelay)
            elapsedMs += delay
            val progress = i.toFloat() / moveSteps.toFloat()
            val microX = (random.nextFloat() * 2f - 1f) * 0.35f
            val microY = (random.nextFloat() * 2f - 1f) * 0.35f
            lastX = (x + totalDriftX * progress + microX).coerceIn(0f, maxX)
            lastY = (y + totalDriftY * progress + microY).coerceIn(0f, maxY)
            // 按下后压力略升再平缓回落，贴合手指软组织形变
            val curve = 0.92f + 0.16f * sin(PI * progress).toFloat()
            steps.add(
                TouchStep(
                    delayMs = delay,
                    action = MotionEvent.ACTION_MOVE,
                    px = lastX,
                    py = lastY,
                    pressure = (basePressure * curve).coerceIn(0.2f, 0.95f),
                    major = baseMajor * (0.95f + 0.1f * sin(PI * progress).toFloat()),
                    minor = baseMinor * (0.95f + 0.1f * sin(PI * progress).toFloat()),
                ),
            )
        }
        val upDelay = max(8L, pressDurationMs - elapsedMs)
        steps.add(
            TouchStep(
                delayMs = upDelay,
                action = MotionEvent.ACTION_UP,
                px = lastX,
                py = lastY,
                pressure = 0f,
                major = baseMajor * 0.9f,
                minor = baseMinor * 0.9f,
            ),
        )

        // 后继步骤在 postDelayed 里跑，异常不能漏出去，否则 Dart 侧永远等不到回复
        fun send(
            action: Int,
            px: Float,
            py: Float,
            pressure: Float,
            major: Float,
            minor: Float,
        ): Boolean {
            if (!webView.isAttachedToWindow) return false
            val event = fingerEvent(
                downTime = downTime,
                eventTime = SystemClock.uptimeMillis(),
                action = action,
                x = px,
                y = py,
                originX = originX,
                originY = originY,
                pressure = pressure,
                touchMajor = major,
                touchMinor = minor,
                deviceId = deviceId,
            )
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

        if (!send(
                MotionEvent.ACTION_DOWN,
                x,
                y,
                (basePressure * 0.85f).coerceIn(0.2f, 0.95f),
                baseMajor * 0.9f,
                baseMinor * 0.9f,
            )
        ) {
            done(failure("detached"))
            return
        }

        fun dispatchStep(index: Int) {
            val step = steps[index]
            webView.postDelayed({
                if (!send(
                        step.action,
                        step.px,
                        step.py,
                        step.pressure,
                        step.major,
                        step.minor,
                    )
                ) {
                    done(failure("detached"))
                    return@postDelayed
                }
                if (index + 1 < steps.size) {
                    dispatchStep(index + 1)
                } else {
                    Log.i(
                        TAG,
                        "已送出点按 (${x.toInt()}, ${y.toInt()}) size=${width}x$height " +
                            "moves=$moveSteps dur=${pressDurationMs}ms",
                    )
                    done(mapOf("ok" to true))
                }
            }, step.delayMs)
        }

        dispatchStep(0)
    }

    /**
     * 按一次真实手指点按的样子构造事件：手指工具类型、压力与接触面积、来自触摸屏设备，
     * 按下后带多帧微小位移再抬起；先按屏幕绝对坐标（origin + local）写入后再
     * offsetLocation(-origin) 还原局部坐标，保证 rawX/rawY 与窗口位置一致。
     */
    private fun fingerEvent(
        downTime: Long,
        eventTime: Long,
        action: Int,
        x: Float,
        y: Float,
        originX: Float,
        originY: Float,
        pressure: Float,
        touchMajor: Float,
        touchMinor: Float,
        deviceId: Int,
    ): MotionEvent {
        val properties = MotionEvent.PointerProperties().apply {
            id = 0
            toolType = MotionEvent.TOOL_TYPE_FINGER
        }
        val coords = MotionEvent.PointerCoords().apply {
            this.x = originX + x
            this.y = originY + y
            this.pressure = pressure
            this.size = (touchMajor / 220f).coerceIn(0.04f, 0.16f)
            this.touchMajor = touchMajor
            this.touchMinor = touchMinor
            this.toolMajor = touchMajor
            this.toolMinor = touchMinor
        }
        val event = MotionEvent.obtain(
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
            deviceId,
            0,
            InputDevice.SOURCE_TOUCHSCREEN,
            0,
        )
        if (originX != 0f || originY != 0f) {
            event.offsetLocation(-originX, -originY)
        }
        return event
    }

    private fun touchscreenDeviceId(): Int =
        InputDevice.getDeviceIds().firstOrNull { id ->
            InputDevice.getDevice(id)?.supportsSource(InputDevice.SOURCE_TOUCHSCREEN) == true
        } ?: 0

    private data class TouchStep(
        val delayMs: Long,
        val action: Int,
        val px: Float,
        val py: Float,
        val pressure: Float,
        val major: Float,
        val minor: Float,
    )

    private companion object {
        const val TAG = "CfNativeClick"
        const val CHANNEL = "com.fluxdo/cf_native_click"
        const val MIN_PRESS_MS = 65L
        const val MAX_PRESS_MS = 135L
        const val MIN_MOVE_STEPS = 3
        const val MAX_MOVE_STEPS = 6
        const val MAX_DRIFT_PX = 1.8f
    }
}
