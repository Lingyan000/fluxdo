package com.github.lingyan000.fluxdo

import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver

/**
 * WebView 的全屏 CustomView 会加到窗口内容区，盖住 Flutter 所在的分支。
 * HCPP 叠加层独立于视图树，需要在原生窗口绘制时同步遮挡，不能等下一帧 Flutter。
 */
internal class HcppOverlayOcclusion private constructor(
    private val content: ViewGroup,
    private val host: View,
    private val onAlphaChanged: (Float) -> Unit,
) : ViewTreeObserver.OnPreDrawListener {
    companion object {
        fun observe(flutterView: View, onAlphaChanged: (Float) -> Unit): HcppOverlayOcclusion? {
            // 主窗口的 FlutterView 包在 Fragment 内，独立窗口则直接挂在内容区。
            var host = flutterView
            while (true) {
                val parent = host.parent as? ViewGroup ?: return null
                if (parent.id == android.R.id.content) {
                    return HcppOverlayOcclusion(parent, host, onAlphaChanged)
                }
                host = parent
            }
        }
    }

    private val observer = content.viewTreeObserver
    var alpha = resolveAlpha()
        private set

    init {
        observer.addOnPreDrawListener(this)
    }

    private fun resolveAlpha(): Float {
        // 普通页面只有宿主一个子节点，不遍历 Flutter 内部的平台视图。
        if (content.childCount < 2 || host.width == 0 || host.height == 0) return 1f
        val hostIndex = content.indexOfChild(host)
        if (hostIndex < 0) return 1f
        for (i in 0 until content.childCount) {
            val view = content.getChildAt(i)
            if (view.z < host.z || (view.z == host.z && i <= hostIndex)) continue
            if (view.visibility != View.VISIBLE || !view.isOpaque ||
                !view.matrix.isIdentity || view.clipBounds != null || view.clipToOutline
            ) continue
            if (view.left <= host.left && view.top <= host.top &&
                view.right >= host.right && view.bottom >= host.bottom
            ) return 0f
        }
        return 1f
    }

    override fun onPreDraw(): Boolean {
        val next = resolveAlpha()
        if (alpha != next) {
            alpha = next
            onAlphaChanged(next)
        }
        return true
    }

    fun dispose() {
        if (observer.isAlive) observer.removeOnPreDrawListener(this)
    }
}
