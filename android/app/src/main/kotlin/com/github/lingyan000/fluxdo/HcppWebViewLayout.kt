package com.github.lingyan000.fluxdo

import android.graphics.Path
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview.InAppWebView
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorView
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorsStack
import java.util.WeakHashMap

/** 一帧中连续出现的 WebView 原本就按合成顺序位于最上层时，无需轮流置顶。 */
internal class HcppWebViewOrder {
    private val views = ArrayList<FlutterMutatorView>(2)

    fun add(view: FlutterMutatorView) {
        if (views.isNotEmpty() && views.first().parent !== view.parent) flush()
        views.add(view)
    }

    fun flush() {
        if (views.isEmpty()) return
        val host = views.first().parent as? ViewGroup
        val start = (host?.childCount ?: 0) - views.size
        if (host == null || start < 0 ||
            views.indices.any { host.getChildAt(start + it) !== views[it] }
        ) {
            for (view in views) view.bringToFront()
        }
        views.clear()
    }
}

// readyToDisplay 每次都会换一个 LayoutParams。使用弱键，原生引擎重新接管后
// 不再复用旧变换，也不会阻止平台视图回收。仅主线程访问。
private val localStacks = WeakHashMap<FrameLayout.LayoutParams, FlutterMutatorsStack>()

/**
 * FlutterMutatorView 绘制时会从矩阵和裁剪路径中减掉 readyToDisplay 的原点。
 * 固定其绘制原点为零，每帧传入等价的局部坐标，真实位置由 View 的边界决定。
 * 复用路径，不改变引擎传入的矩阵和裁剪，也不改动 WebView 自己的布局请求。
 */
private fun FlutterMutatorView.moveWebView(
    x: Int, y: Int, width: Int, height: Int, source: FlutterMutatorsStack,
) {
    var params = layoutParams as FrameLayout.LayoutParams
    var local = localStacks[params]
    if (local == null) {
        local = FlutterMutatorsStack()
        readyToDisplay(local, 0, 0, width, height)
        params = layoutParams as FrameLayout.LayoutParams
        localStacks[params] = local
    }
    val dx = -x.toFloat()
    val dy = -y.toFloat()
    local.finalMatrix.set(source.finalMatrix)
    local.finalMatrix.postTranslate(dx, dy)
    val paths = local.finalClippingPaths
    val clips = source.finalClippingPaths
    while (paths.size > clips.size) paths.removeAt(paths.lastIndex)
    for (i in clips.indices) {
        if (i == paths.size) paths.add(Path())
        paths[i].set(clips[i])
        paths[i].offset(dx, dy)
    }
    // 同步边距，后续窗口或网页独立发起布局时仍停留在最新位置。
    params.leftMargin = x
    params.topMargin = y
    offsetLeftAndRight(x - left)
    offsetTopAndBottom(y - top)
    invalidate()
}

/**
 * HCPP 滚动时由 FlutterMutatorView 处理每帧的位移和裁剪。引擎还会给里面的
 * WebView 容器重复设置相同的布局参数，强制它重新测量和布局。仅在子视图已经
 * 满足 PlatformViewsController2.onDisplayPlatformView 的布局时省略这一步。
 */
internal fun updateWebViewPosition(
    view: View?, x: Int, y: Int, width: Int, height: Int,
    viewWidth: Int, viewHeight: Int, mutators: FlutterMutatorsStack,
    order: HcppWebViewOrder,
): Boolean {
    if (view !is ViewGroup || !view.isLaidOut) return false
    if (!view.containsWebView()) return false
    val parent = view.parent as? FlutterMutatorView ?: return false
    if (parent.visibility != View.VISIBLE || parent.childCount != 1) return false
    val host = parent.parent as? FrameLayout ?: return false
    val outer = parent.layoutParams as? FrameLayout.LayoutParams ?: return false
    if (mutators.finalOpacity != 1f || !parent.isLaidOut ||
        host.paddingLeft != 0 || host.paddingTop != 0 ||
        outer.gravity != (Gravity.LEFT or Gravity.TOP) ||
        outer.width != width || outer.height != height ||
        parent.width != width || parent.height != height
    ) return false
    val params = view.layoutParams as? FrameLayout.LayoutParams ?: return false
    if (params.width != viewWidth || params.height != viewHeight ||
        params.gravity != (Gravity.LEFT or Gravity.TOP) ||
        params.leftMargin != 0 || params.topMargin != 0 ||
        params.rightMargin != 0 || params.bottomMargin != 0 || params.isMarginRelative
    ) return false

    parent.moveWebView(x, y, width, height, mutators)
    order.add(parent)
    return true
}

private fun ViewGroup.containsWebView(): Boolean {
    for (i in 0 until childCount) {
        if (getChildAt(i) is InAppWebView) return true
    }
    return false
}
