package com.github.lingyan000.fluxdo.webview

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.os.Build
import android.view.PixelCopy
import android.view.View
import android.view.ViewGroup
import android.view.Window
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import kotlin.math.roundToInt

private const val MAX_PIXELS = 16_777_216
private val encoder = worker()

/** 尺寸和裁切只作用于已绘制的画面，避免改变 Chromium 对网页可见范围的判断。 */
internal class WebViewCapture(private val view: FluxWebView) {
    private var busy = false

    fun capture(args: Args, reply: Reply, raw: Boolean, window: Window?) {
        val width = view.width
        val height = view.height
        if (busy || width <= 0 || height <= 0) return reply.success(null)
        if (raw && (!view.isShown || view.isInFullscreen || args.number("pixelWidth") < 1)) {
            return reply.success(null)
        }
        val guardOverlay = raw && args.flag("guardOverlay")
        // 顶栏取样禁止退回主线程整页绘制。
        if (guardOverlay && Build.VERSION.SDK_INT < 26) return reply.success(null)
        val dpi = view.resources.displayMetrics.density.toDouble()
        val region = Rect(0, 0, width, height)
        if (args["width"] != null && args["height"] != null) {
            val x = args.number("x")
            val y = args.number("y")
            if (!region.intersect((x * dpi).roundToInt(), (y * dpi).roundToInt(),
                    ((x + args.number("width")) * dpi).roundToInt(),
                    ((y + args.number("height")) * dpi).roundToInt())) return reply.success(null)
        }
        val target = if (raw) args.number("pixelWidth") else args.number("snapshotWidth") * dpi
        val w = if (target > 0) target.roundToInt().coerceAtLeast(1) else region.width()
        val h = (region.height() * (w.toDouble() / region.width())).roundToInt().coerceAtLeast(1)
        if (w.toLong() * h > MAX_PIXELS) return reply.success(null)
        busy = true
        try {
            if (raw && Build.VERSION.SDK_INT >= 26 && args.flag("window")) {
                // 只对当前窗口中确实可见、没有同层遮挡的区域使用 PixelCopy。
                val origin = IntArray(2)
                view.getLocationInWindow(origin)
                val source = Rect(region).apply { offset(origin[0], origin[1]) }
                val visible = Rect()
                if (window == null || view.rootView !== window.decorView ||
                    !view.getLocalVisibleRect(visible)) return finish(reply)
                // getLocalVisibleRect 包括网页自己的滚动偏移，region 相对于可视区域。
                visible.offset(-view.scrollX, -view.scrollY)
                if (!visible.contains(region) || guardOverlay && covered(source)) return finish(reply)
                val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                try {
                    PixelCopy.request(window, source, bitmap, { status ->
                        val position = IntArray(2)
                        view.getLocationInWindow(position)
                        if (status == PixelCopy.SUCCESS && view.isShown && !view.isInFullscreen &&
                            view.width == width && view.height == height &&
                            position.contentEquals(origin) && view.rootView === window.decorView &&
                            (!guardOverlay || !covered(source))) {
                            deliver(bitmap, args, reply, raw)
                        } else {
                            bitmap.recycle()
                            finish(reply)
                        }
                    }, main)
                } catch (e: RuntimeException) {
                    bitmap.recycle()
                    throw e
                }
                return
            }
            // 菜单与网页在同一窗口层时，复制窗口会把按钮再喂给下一张底图。
            // 仅在完整、原尺寸画布绘制一次。禁止给 WebView 传缩放或局部裁切。
            if (width.toLong() * height > MAX_PIXELS) return finish(reply)
            val frame = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            try {
                view.draw(Canvas(frame).apply {
                    translate(-view.scrollX.toFloat(), -view.scrollY.toFloat())
                })
            } catch (e: RuntimeException) {
                frame.recycle()
                throw e
            }
            deliver(frame, args, reply, raw, region, w, h)
        } catch (e: RuntimeException) {
            finish(reply)
        }
    }

    // 普通混合合成的前景是网页上方的兄弟视图。可见矩形只反映父级裁切，
    // 不包含这些遮挡。仅在停稳取样时检查，位置均按窗口坐标计算。
    private fun covered(source: Rect): Boolean {
        val origin = IntArray(2)
        var child: View = view
        while (child.parent is ViewGroup) {
            val parent = child.parent as ViewGroup
            val index = parent.indexOfChild(child)
            for (i in 0 until parent.childCount) {
                val other = parent.getChildAt(i)
                if (other === child || other.visibility != View.VISIBLE || other.alpha == 0f) continue
                if (other.z < child.z || (other.z == child.z && i < index)) continue
                other.getLocationInWindow(origin)
                if (source.intersects(origin[0], origin[1],
                        origin[0] + other.width, origin[1] + other.height)) return true
            }
            child = parent
        }
        return false
    }

    private fun finish(reply: Reply, value: Any? = null) {
        busy = false
        reply.success(value)
    }

    private fun deliver(frame: Bitmap, args: Args, reply: Reply, raw: Boolean,
                        region: Rect? = null, w: Int = frame.width, h: Int = frame.height) {
        // 交还位图后再通知调用者，下一条边缘取色就能立即开始。
        encoder.execute {
            var bitmap = frame
            val result = try {
                if (region != null && (frame.width != w || frame.height != h ||
                        region.width() != w || region.height() != h)) {
                    bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                    try {
                        Canvas(bitmap).drawBitmap(frame, region, Rect(0, 0, w, h), Paint(Paint.FILTER_BITMAP_FLAG))
                    } finally {
                        frame.recycle()
                    }
                }
                if (raw) {
                    val pixels = ByteBuffer.allocate(bitmap.byteCount)
                    bitmap.copyPixelsToBuffer(pixels)
                    mapOf("width" to w, "height" to h, "pixels" to pixels.array())
                } else {
                    val bytes = ByteArrayOutputStream()
                    val format = if (args.flag("jpeg")) Bitmap.CompressFormat.JPEG else Bitmap.CompressFormat.PNG
                    if (bitmap.compress(format, args.number("quality").toInt(), bytes)) bytes.toByteArray() else null
                }
            } catch (e: Exception) {
                null
            } finally {
                bitmap.recycle()
            }
            main.post { finish(reply, result) }
        }
    }
}
