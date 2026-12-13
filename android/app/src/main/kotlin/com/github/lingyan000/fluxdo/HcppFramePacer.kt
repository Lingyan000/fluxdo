package com.github.lingyan000.fluxdo

import android.os.Build
import android.os.SystemClock
import android.view.Choreographer
import android.view.SurfaceControl.Transaction
import androidx.annotation.RequiresApi
import java.util.ArrayDeque

/**
 * HCPP 的两次 applyTransactionOnDraw 如果赶在同一次窗口绘制前，
 * 同一图层的前一张缓冲就会被覆盖。独立的 Flutter 帧可以跟随屏幕刷新直接提交。
 * 有原生视图参与时必须把整个批次交还 Flutter，让窗口和内容一起变化。
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
internal class HcppFramePacer(
    private val publishToWindow: (Transaction) -> Unit,
) : Choreographer.FrameCallback {
    // 只有尚未交换的光栅事务跨线程共享。已交换的帧与回调均由主线程管理。
    private val pending = ArrayList<Transaction>(2)
    private val frames = ArrayDeque<Transaction>(2)
    private var waitingForWindow = false
    private var lastEnqueueNanos = 0L

    fun publish(tx: Transaction) {
        synchronized(pending) { pending.add(tx) }
    }

    /** 每次引擎 swap 时调用。返回 true 表示该帧无需再走窗口的 swap/end。 */
    fun swap(independent: Boolean, singleLayer: Boolean = false): Boolean {
        val scheduled = waitingForWindow || frames.isNotEmpty()
        val full = frames.size == 2
        val frame = synchronized(pending) {
            // 仅有主层时，引擎每次提交对应一次 swap，两帧先后发布也能依次取走。
            // 创建过浮层后，多笔可能属于同一帧，不能拆分。
            val separate = pending.size == 1 || (singleLayer && pending.isNotEmpty())
            if (independent && separate && (!full || !waitingForWindow)) {
                pending.removeAt(0)
            } else {
                handOffToWindow()
                null
            }
        }
        if (!scheduled) Choreographer.getInstance().postFrameCallback(this)
        if (frame == null) {
            // 窗口事务要到 traversal 才生效，后续独立帧不能在它之前上屏。
            waitingForWindow = true
            return false
        }
        // 高频快滑允许提前一帧。降频或回调推迟时，不能让每张新图都多等一轮。
        val now = SystemClock.elapsedRealtimeNanos()
        val overdue = frames.isNotEmpty() && now - lastEnqueueNanos >= 1_000_000_000L / 60
        if (full || (overdue && !waitingForWindow)) frames.removeFirst().apply()
        frames.addLast(frame)
        lastEnqueueNanos = now
        return true
    }

    override fun doFrame(frameTimeNanos: Long) {
        if (waitingForWindow) {
            waitingForWindow = false
        } else {
            frames.pollFirst()?.apply()
        }
        if (frames.isNotEmpty()) Choreographer.getInstance().postFrameCallback(this)
    }

    private fun handOffToWindow() {
        while (frames.isNotEmpty()) publishToWindow(frames.removeFirst())
        pending.forEach(publishToWindow)
        pending.clear()
    }

    /** 在旧 Surface 失效前完成已接管的提交。引擎仍可能持有光栅事务，不能 close。 */
    fun reset() {
        if (waitingForWindow || frames.isNotEmpty()) {
            Choreographer.getInstance().removeFrameCallback(this)
        }
        // 尺寸变化也会触发重置，不能让已排队的帧越过尚未绘制的窗口。
        if (!waitingForWindow) {
            while (frames.isNotEmpty()) frames.removeFirst().apply()
        }
        synchronized(pending) { handOffToWindow() }
        waitingForWindow = false
    }
}
